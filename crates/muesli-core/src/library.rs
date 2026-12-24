use rusqlite::{Connection, Result, params};
use std::path::Path;

pub(crate) fn initialize(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS transcripts (
            recording TEXT PRIMARY KEY NOT NULL, model TEXT NOT NULL, body TEXT NOT NULL,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE IF NOT EXISTS meeting_text (
            recording TEXT PRIMARY KEY NOT NULL, summary TEXT NOT NULL, notes TEXT NOT NULL,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );",
    )
}

pub struct Meeting {
    pub recording: String,
    pub timestamp: i64,
    pub summary: String,
    pub notes: String,
    pub transcript: String,
}

pub fn meetings(path: &Path) -> Result<Vec<Meeting>> {
    let db = Connection::open(path)?;
    initialize(&db)?;
    let mut statement = db.prepare(
        "SELECT recording, CAST(strftime('%s', COALESCE(m.created_at,t.created_at)) AS INTEGER),
                COALESCE(summary,''), COALESCE(notes,''), COALESCE(body,'')
         FROM (SELECT recording FROM transcripts UNION SELECT recording FROM meeting_text)
         LEFT JOIN transcripts t USING(recording)
         LEFT JOIN meeting_text m USING(recording)",
    )?;
    statement
        .query_map([], |row| {
            Ok(Meeting {
                recording: row.get(0)?,
                timestamp: row.get(1)?,
                summary: row.get(2)?,
                notes: row.get(3)?,
                transcript: row.get(4)?,
            })
        })?
        .collect()
}

pub fn save(path: &Path, recording: &str, summary: &str, notes: &str) -> Result<()> {
    let db = Connection::open(path)?;
    initialize(&db)?;
    db.execute(
        "INSERT INTO meeting_text (recording,summary,notes) VALUES (?1,?2,?3)
         ON CONFLICT(recording) DO UPDATE SET summary=excluded.summary, notes=excluded.notes",
        params![recording, summary, notes],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notes_survive_reopening_without_a_transcript() {
        let path = std::env::temp_dir().join(format!("muesli-{}.sqlite", std::process::id()));
        std::fs::File::create_new(&path).unwrap();
        save(&path, "a", "", "draft").unwrap();
        save(&path, "a", "summary", "edited").unwrap();
        let rows = meetings(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].notes, "edited");
        assert_eq!(rows[0].summary, "summary");
        assert!(rows[0].transcript.is_empty());
    }

    #[test]
    fn inaccessible_database_is_an_error_not_an_empty_library() {
        let directory = std::env::temp_dir();
        assert!(meetings(&directory).is_err());
        assert!(save(&directory, "a", "", "").is_err());
    }
}
