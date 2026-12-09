//! The one setting the Rust side reads from the config file, which holds more: the backend
//! validates the rest.

use std::fs;

use akshually::Settings;

mod support;

use support::fixtures::TestDirs;

#[test]
fn a_config_file_with_other_keys_and_check_for_updates_off_reads_as_off() {
    let dirs = TestDirs::new();
    let config = dirs.config();
    fs::write(
        &config,
        "untracked = false\nnotifications = true\ncheck_for_updates = false\nsome_future_key = 3\n\n\
         [[hosts]]\nhost = \"git.example.test\"\ntoken = \"pasted\"\n",
    )
    .unwrap();

    let settings = Settings::load(&config).unwrap();

    assert!(!settings.check_for_updates);
}

#[test]
fn checking_for_updates_is_on_by_default() {
    let dirs = TestDirs::new();
    let config = dirs.config();
    fs::write(&config, "untracked = false\n").unwrap();

    assert!(Settings::load(&config).unwrap().check_for_updates, "a config without the key");
    assert!(Settings::load(&dirs.path().join("missing.toml")).unwrap().check_for_updates, "no config file");
}

#[test]
fn a_config_file_that_is_not_toml_is_an_error_naming_it() {
    let dirs = TestDirs::new();
    let config = dirs.config();
    fs::write(&config, "check_for_updates = = 1\n").unwrap();

    let error = Settings::load(&config).unwrap_err();

    assert!(error.to_string().contains(&config.display().to_string()), "{error}");
}
