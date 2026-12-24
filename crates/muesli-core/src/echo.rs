use crate::transcription::Failure;
use sonora::{
    AudioProcessing, Config, StreamConfig,
    config::{EchoCanceller3Config, MaxProcessingRate},
};

const FRAME: usize = 480; // 10 ms of mono 48 kHz PCM
// Give AEC3 a 40 ms reference lead even for simultaneous mic and system timestamps.
const LEAD: usize = 4 * FRAME;
// Sonora 0.3's 48 kHz AEC3 and band filters add 430 samples of impulse delay.
const LATENCY: usize = LEAD + 430;

pub struct EchoCanceller {
    processor: AudioProcessing,
    skip: usize,
}

fn samples(bytes: &[u8]) -> impl Iterator<Item = i16> {
    bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|b| i16::from_le_bytes(*b))
}

impl Default for EchoCanceller {
    fn default() -> Self {
        let mut config = Config {
            echo_canceller: Some(Default::default()),
            ..Default::default()
        };
        config.pipeline.maximum_internal_processing_rate = MaxProcessingRate::Rate48kHz;
        let mut aec = EchoCanceller3Config::default();
        aec.delay.fixed_capture_delay_samples = LEAD / 3; // 16 kHz subbands
        let format = StreamConfig::new(48_000, 1);
        Self {
            processor: AudioProcessing::builder()
                .config(config)
                .echo_canceller3_config(aec)
                .capture_config(format)
                .render_config(format)
                .build(),
            skip: LATENCY,
        }
    }
}

impl EchoCanceller {
    // Both tracks are anchored to host time. AEC3 estimates the acoustic delay.
    pub fn process(&mut self, mic: &[u8], system: &[u8], last: bool) -> Result<Vec<u8>, Failure> {
        if mic.len() != system.len()
            || mic.is_empty()
            || mic.len() > 2 * 48_000
            || !mic.len().is_multiple_of(if last { 2 } else { 2 * FRAME })
        {
            return Err(Failure::Audio);
        }
        let count = mic.len() / 2 + if last { LATENCY } else { 0 };
        let mut clean = Vec::with_capacity(count * 2);
        let mut input = [0; FRAME];
        let mut output = [0; FRAME];
        let mut mic = samples(mic);
        let mut system = samples(system);
        for offset in (0..count).step_by(FRAME) {
            input.fill_with(|| system.next().unwrap_or_default());
            self.processor
                .process_render_i16(&input, &mut output)
                .map_err(|_| Failure::Audio)?;
            input.fill_with(|| mic.next().unwrap_or_default());
            self.processor
                .process_capture_i16(&input, &mut output)
                .map_err(|_| Failure::Audio)?;
            let end = FRAME.min(count - offset);
            for sample in &output[self.skip.min(end)..end] {
                clean.extend_from_slice(&sample.to_le_bytes());
            }
            self.skip = self.skip.saturating_sub(end);
        }
        Ok(clean)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_incomplete_and_mismatched_pcm() {
        let mut aec = EchoCanceller::default();
        for (mic, system, last) in [(0, 0, true), (2, 4, true), (3, 3, true), (4, 4, false)] {
            assert!(aec.process(&vec![0; mic], &vec![0; system], last).is_err());
        }
    }

    #[test]
    fn suppresses_delayed_echo_while_preserving_overlapping_input() {
        let mut seed = 42u32;
        let mut filtered = 0;
        let mut noise = || {
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            filtered = (filtered * 7 + (seed as i32 >> 17)) / 8;
            filtered as i16
        };
        let rate = 48_000;
        let system: Vec<_> = (0..rate * 8).map(|_| noise()).collect();
        let near: Vec<_> = (0..system.len())
            .map(|i| if i >= rate * 6 { noise() } else { 0 })
            .collect();
        for delay in [0, 1920] {
            let mic: Vec<_> = near
                .iter()
                .enumerate()
                .map(|(i, x)| x + if i >= delay { system[i - delay] / 4 } else { 0 })
                .collect();
            let bytes = |s: &[i16]| s.iter().flat_map(|x| x.to_le_bytes()).collect::<Vec<_>>();
            let mut aec = EchoCanceller::default();
            let mut clean = Vec::new();
            for (i, (m, s)) in mic.chunks(rate).zip(system.chunks(rate)).enumerate() {
                let out = aec.process(&bytes(m), &bytes(s), i == 7).unwrap();
                clean.extend(samples(&out));
            }
            let power = |s: &[i16]| s.iter().map(|&x| (x as f64).powi(2)).sum::<f64>();
            let echo = 4 * rate..6 * rate;
            let ratio = power(&clean[echo.clone()]) / power(&mic[echo]);
            assert!(ratio < 0.01, "remaining echo power: {ratio}");
            let overlap = &near[7 * rate..];
            let gain = clean[7 * rate..]
                .iter()
                .zip(overlap)
                .map(|(&x, &y)| x as f64 * y as f64)
                .sum::<f64>()
                / power(overlap);
            assert!(gain > 0.5, "near-end gain: {gain}");
        }
    }

    #[test]
    fn preserves_timing_and_flushes_the_last_partial_frame() {
        let mut aec = EchoCanceller::default();
        let mut mic = vec![0; 48_000 + 37];
        mic[12_000] = 16000_i16;
        mic[48_010] = 16000;
        let bytes: Vec<_> = mic.iter().flat_map(|x| x.to_le_bytes()).collect();
        let mut out = aec.process(&bytes[..96000], &[0; 96000], false).unwrap();
        out.extend(aec.process(&bytes[96000..], &[0; 74], true).unwrap());
        assert_eq!(out.len(), bytes.len());
        let samples: Vec<_> = samples(&out).collect();
        for (start, end, pos) in [(0, 24000, 12000), (24000, samples.len(), 48010)] {
            let peak = (start..end)
                .max_by_key(|&i| samples[i].unsigned_abs())
                .unwrap();
            assert_eq!(peak, pos);
            assert!(samples[peak] > 8000);
        }
    }
}
