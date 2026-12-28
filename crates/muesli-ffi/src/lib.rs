uniffi::setup_scaffolding!();

use muesli_core::library;
use muesli_core::summary;
use muesli_core::transcription::{Failure, Transcription};
use std::sync::Mutex;

#[derive(uniffi::Enum)]
pub enum SummaryFormat {
    Chat,
    Router,
    Anthropic,
    Responses,
}

impl From<SummaryFormat> for summary::Format {
    fn from(format: SummaryFormat) -> Self {
        match format {
            SummaryFormat::Chat => Self::Chat,
            SummaryFormat::Router => Self::Router,
            SummaryFormat::Anthropic => Self::Anthropic,
            SummaryFormat::Responses => Self::Responses,
        }
    }
}

#[uniffi::export]
pub fn default_summary_prompt() -> String {
    summary::DEFAULT_PROMPT.to_owned()
}

#[uniffi::export]
pub fn summary_payload(
    format: SummaryFormat,
    model: String,
    prompt: String,
    transcript: String,
    notes: Option<String>,
) -> Vec<u8> {
    summary::request(
        format.into(),
        &model,
        &prompt,
        &transcript,
        notes.as_deref(),
    )
}

#[uniffi::export]
pub fn summary_report(format: SummaryFormat, data: Vec<u8>) -> Option<String> {
    summary::report(format.into(), &data)
}

#[derive(uniffi::Record)]
pub struct Meeting {
    pub recording: String,
    pub timestamp: i64,
    pub summary: String,
    pub notes: String,
    pub transcript: String,
}

#[uniffi::export]
pub fn list_meetings(database: String) -> Result<Vec<Meeting>, TranscriptionError> {
    let rows = library::meetings(database.as_ref()).map_err(|_| TranscriptionError::Storage)?;
    Ok(rows
        .into_iter()
        .map(|m| Meeting {
            recording: m.recording,
            timestamp: m.timestamp,
            summary: m.summary,
            notes: m.notes,
            transcript: m.transcript,
        })
        .collect())
}

#[uniffi::export]
pub fn save_meeting_text(
    database: String,
    recording: String,
    summary: String,
    notes: String,
) -> Result<(), TranscriptionError> {
    library::save(database.as_ref(), &recording, &summary, &notes)
        .map_err(|_| TranscriptionError::Storage)
}

#[uniffi::export]
pub fn delete_meeting(home: String, recording: String) -> Result<(), TranscriptionError> {
    library::delete(home.as_ref(), &recording).map_err(|_| TranscriptionError::Storage)
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum TranscriptionError {
    #[error("Cannot load this model.")]
    Model,
    #[error("Audio could not be transcribed.")]
    Audio,
    #[error("No speech detected.")]
    NoSpeech,
    #[error("Cannot save the transcript.")]
    Storage,
}

impl From<Failure> for TranscriptionError {
    fn from(error: Failure) -> Self {
        match error {
            Failure::Model => Self::Model,
            Failure::Audio | Failure::Decode => Self::Audio,
            Failure::NoSpeech => Self::NoSpeech,
            Failure::Storage => Self::Storage,
        }
    }
}

#[derive(Default, uniffi::Object)]
pub struct EchoCanceller(Mutex<muesli_core::echo::EchoCanceller>);

#[uniffi::export]
impl EchoCanceller {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    pub fn process(
        &self,
        mic: Vec<u8>,
        system: Vec<u8>,
        last: bool,
    ) -> Result<Vec<u8>, TranscriptionError> {
        Ok(self.0.lock().unwrap().process(&mic, &system, last)?)
    }
}

#[derive(uniffi::Object)]
pub struct LocalTranscriber(Mutex<Transcription>);

#[uniffi::export]
impl LocalTranscriber {
    #[uniffi::constructor]
    pub fn new(path: String) -> Result<Self, TranscriptionError> {
        Ok(Self(Mutex::new(Transcription::load(path.as_ref())?)))
    }

    pub fn append(&self, mic: Vec<u8>, system: Vec<u8>) -> Result<(), TranscriptionError> {
        Ok(self.0.lock().unwrap().append(&mic, &system)?)
    }

    pub fn save(
        &self,
        database: String,
        recording: String,
        model: String,
    ) -> Result<String, TranscriptionError> {
        Ok(self
            .0
            .lock()
            .unwrap()
            .save(database.as_ref(), &recording, &model)?)
    }
}

#[uniffi::export]
pub fn core_version() -> String {
    muesli_core::VERSION.to_owned()
}
