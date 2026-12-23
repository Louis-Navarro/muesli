uniffi::setup_scaffolding!();

use muesli_core::transcription::{Failure, Transcription};
use std::sync::Mutex;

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
