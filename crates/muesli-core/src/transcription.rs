use rusqlite::{Connection, params};
use std::{fmt::Write, path::Path, sync::Once};
use transcribe_cpp::{Model, RunOptions, Session, Transcript};

const RATE: usize = 16_000;

#[derive(Debug)]
pub enum Failure {
    Model,
    Audio,
    Decode,
    NoSpeech,
    Storage,
}

pub struct Transcription {
    session: Session,
    frames: u64,
    text: String,
}

impl Transcription {
    pub fn load(path: &Path) -> Result<Self, Failure> {
        static INIT: Once = Once::new();
        INIT.call_once(transcribe_cpp::disable_logging);
        let session = Model::load(path)
            .and_then(|model| model.session())
            .map_err(|_| Failure::Model)?;
        Ok(Self {
            session,
            frames: 0,
            text: String::new(),
        })
    }

    // Both tracks are read in lockstep. Only the current chunk crosses the FFI.
    pub fn append(&mut self, mic: &[u8], system: &[u8]) -> Result<(), Failure> {
        if mic.len() != system.len() || mic.is_empty() || mic.len() > RATE * 30 * 4 {
            return Err(Failure::Audio);
        }
        let mut lines = Vec::new();
        for (speaker, bytes) in [("You", mic), ("Others", system)] {
            let pcm = samples(bytes)?;
            let Some(first) = pcm.iter().position(|x| x.abs() > 0.001) else {
                continue;
            };
            // Keep a short lead-in while avoiding long silent prefixes on sparse tracks.
            let start = first.saturating_sub(RATE / 4);
            let mut audio = &pcm[start..];
            let mut padded;
            if audio.len() < RATE {
                padded = audio.to_vec();
                padded.resize(RATE, 0.);
                audio = &padded;
            }
            let result = self
                .session
                .run(audio, &RunOptions::default())
                .map_err(|_| Failure::Decode)?;
            let offset = (self.frames + start as u64) * 1000 / RATE as u64;
            add_lines(&mut lines, speaker, offset, result);
        }
        render(&mut self.text, lines);
        self.frames += (mic.len() / 4) as u64;
        Ok(())
    }

    pub fn save(&self, database: &Path, recording: &str, model: &str) -> Result<String, Failure> {
        if self.text.is_empty() {
            return Err(Failure::NoSpeech);
        }
        let db = Connection::open(database).map_err(|_| Failure::Storage)?;
        store(&db, recording, model, &self.text).map_err(|_| Failure::Storage)?;
        Ok(self.text.clone())
    }
}

fn samples(bytes: &[u8]) -> Result<Vec<f32>, Failure> {
    let (frames, remainder) = bytes.as_chunks::<4>();
    if !remainder.is_empty() {
        return Err(Failure::Audio);
    }
    frames
        .iter()
        .map(|frame| {
            let value = f32::from_le_bytes(*frame);
            if value.is_finite() {
                Ok(value.clamp(-1., 1.))
            } else {
                Err(Failure::Audio)
            }
        })
        .collect()
}

type Line = (u64, &'static str, String);

fn add_lines(lines: &mut Vec<Line>, speaker: &'static str, offset: u64, result: Transcript) {
    let before = lines.len();
    for segment in result.segments {
        if !segment.text.trim().is_empty() {
            lines.push((offset + segment.t0_ms.max(0) as u64, speaker, segment.text));
        }
    }
    if before == lines.len() && !result.text.trim().is_empty() {
        lines.push((offset, speaker, result.text));
    }
}

fn render(text: &mut String, mut lines: Vec<Line>) {
    lines.sort_by_key(|line| line.0);
    for (ms, speaker, words) in lines {
        let sec = ms / 1000;
        writeln!(
            text,
            "[{:02}:{:02}:{:02}] {speaker}: {}",
            sec / 3600,
            sec / 60 % 60,
            sec % 60,
            words.trim()
        )
        .unwrap();
    }
}

fn store(db: &Connection, recording: &str, model: &str, text: &str) -> rusqlite::Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS transcripts (
        recording TEXT PRIMARY KEY NOT NULL, model TEXT NOT NULL, body TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
    )",
    )?;
    db.execute(
        "INSERT INTO transcripts (recording, model, body) VALUES (?1, ?2, ?3)
                ON CONFLICT(recording) DO UPDATE SET model=excluded.model, body=excluded.body,
                created_at=CURRENT_TIMESTAMP",
        params![recording, model, text],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use transcribe_cpp::Segment;

    #[test]
    fn preserves_offsets_and_merges_sources() {
        let mut lines = vec![];
        add_lines(
            &mut lines,
            "You",
            60_000,
            Transcript {
                segments: vec![Segment {
                    t0_ms: 3600,
                    text: " second ".into(),
                    ..Default::default()
                }],
                ..Default::default()
            },
        );
        add_lines(
            &mut lines,
            "Others",
            61_000,
            Transcript {
                text: "first".into(),
                ..Default::default()
            },
        );
        let mut text = String::new();
        render(&mut text, lines);
        assert_eq!(text, "[00:01:01] Others: first\n[00:01:03] You: second\n");
    }

    #[test]
    fn invalid_audio_and_missing_model_fail() {
        assert!(samples(&[1, 2]).is_err());
        assert!(samples(&f32::NAN.to_le_bytes()).is_err());
        assert!(Transcription::load(Path::new("missing.gguf")).is_err());
    }

    #[test]
    fn retry_is_atomic() {
        let db = Connection::open_in_memory().unwrap();
        store(&db, "a", "m", "original").unwrap();
        db.execute_batch("PRAGMA query_only=ON").unwrap();
        assert!(store(&db, "a", "m", "failed").is_err());
        let read = || {
            db.query_row("SELECT body FROM transcripts", [], |row| {
                row.get::<_, String>(0)
            })
            .unwrap()
        };
        assert_eq!(read(), "original");
        db.execute_batch("PRAGMA query_only=OFF").unwrap();
        store(&db, "a", "m", "retry").unwrap();
        assert_eq!(read(), "retry");
    }
}
