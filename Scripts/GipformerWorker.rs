// Built as an extra binary in BKAI's pinned gipformer-ort crate.
#[path = "../model.rs"]
mod model;

use anyhow::{Result, ensure};
use gipformer_core::audio::{MIN_SAMPLES, SAMPLE_RATE};
use std::io::{self, Read, Write};
use std::path::PathBuf;

// Private pipes only. An LE u32 prefixes each block of 16 kHz mono f32
// samples on input, and each UTF-8 byte string on output.
fn main() -> Result<()> {
    let dir = PathBuf::from(std::env::current_exe()?.parent().unwrap());
    let env = model::environment(&dir)?;
    let weights = std::env::args_os().nth(1).map(PathBuf::from).unwrap_or(dir);
    let mut recognizer = model::Recognizer::load(&env, &weights, 1, 4)?;
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut header = [0; 4];
    while input.read_exact(&mut header).is_ok() {
        let count = u32::from_le_bytes(header) as usize;
        ensure!((MIN_SAMPLES..=25 * SAMPLE_RATE).contains(&count));
        let mut bytes = vec![0; count * 4];
        input.read_exact(&mut bytes)?;
        let samples: Vec<f32> = bytes
            .chunks_exact(4)
            .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
            .collect();
        ensure!(samples.iter().all(|s| s.is_finite()));
        // The transducer can emit a filler even on digital silence.
        let text = if samples.iter().any(|v| v.abs() > 0.0001) {
            recognizer.transcribe(&samples)?
        } else {
            String::new()
        };
        let text = text.trim();
        output.write_all(&(text.len() as u32).to_le_bytes())?;
        output.write_all(text.as_bytes())?;
        output.flush()?;
    }
    Ok(())
}
