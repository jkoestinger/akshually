//! The one setting the Rust side reads from akshually's config file.

use std::path::{Path, PathBuf};

use serde::Deserialize;

/// The settings the shell reads. The config file holds more, which the backend validates and
/// this ignores; keys missing from it keep their defaults.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Whether the app looks for a newer release of akshually, at launch and then daily, and
    /// offers it (ADR 0003). CLI calls never look.
    pub check_for_updates: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { check_for_updates: true }
    }
}

/// Why the config file couldn't be read.
#[derive(Debug, thiserror::Error)]
pub enum SettingsError {
    /// Reading the config file from disk failed.
    #[error("can't read {path}: {source}")]
    Read {
        /// The config file path that couldn't be read.
        path: PathBuf,
        /// The underlying I/O error.
        source: std::io::Error,
    },
    /// Parsing the config file as TOML failed.
    #[error("{path} is not a valid akshually config: {source}")]
    Parse {
        /// The config file path that couldn't be parsed.
        path: PathBuf,
        /// The TOML deserialisation error.
        source: Box<toml::de::Error>,
    },
}

impl Settings {
    /// The config file: `AKSHUALLY_CONFIG`, else `config.toml` in the platform's config dir
    /// (`~/.config/akshually` on Linux, `~/Library/Application Support/akshually` on macOS).
    pub fn file_from_env() -> PathBuf {
        std::env::var_os("AKSHUALLY_CONFIG").map(PathBuf::from).unwrap_or_else(|| {
            dirs::config_dir().unwrap_or_else(std::env::temp_dir).join("akshually").join("config.toml")
        })
    }

    /// Reads the settings from the TOML file at `path`; defaults when there is no such file.
    pub fn load(path: &Path) -> Result<Settings, SettingsError> {
        let text = match std::fs::read_to_string(path) {
            Ok(text) => text,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Settings::default()),
            Err(source) => return Err(SettingsError::Read { path: path.to_owned(), source }),
        };
        toml::from_str(&text).map_err(|source| SettingsError::Parse { path: path.to_owned(), source: Box::new(source) })
    }
}
