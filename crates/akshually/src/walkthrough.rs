//! Upfront validation of Walkthrough JSON documents passed to `akshually walkthrough`.

use std::collections::HashSet;
use std::path::{Component, Path};

use serde_json::Value;

/// Why a Walkthrough JSON document was rejected before contacting the app.
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
#[error("{0}")]
pub struct WalkthroughValidationError(String);

impl WalkthroughValidationError {
    fn new(message: impl Into<String>) -> Self {
        Self(message.into())
    }
}

/// Parses and validates a Walkthrough JSON document.
///
/// When `standalone` is `true`, `"diff"` code pointers are rejected because standalone
/// Walkthroughs have no Changeset.
pub fn validate_walkthrough_json(input: &str, standalone: bool) -> Result<Value, WalkthroughValidationError> {
    let value: Value = serde_json::from_str(input)
        .map_err(|err| WalkthroughValidationError::new(format!("invalid Walkthrough JSON: {err}")))?;
    validate_document(&value, standalone)?;
    Ok(value)
}

fn validate_document(value: &Value, standalone: bool) -> Result<(), WalkthroughValidationError> {
    let obj = value
        .as_object()
        .ok_or_else(|| WalkthroughValidationError::new("Walkthrough document must be a JSON object"))?;

    require_non_empty_string(obj.get("title"), "Walkthrough `title`")?;
    optional_string(obj.get("summary"), "Walkthrough `summary`")?;

    let steps = obj
        .get("steps")
        .and_then(Value::as_array)
        .filter(|arr| !arr.is_empty())
        .ok_or_else(|| WalkthroughValidationError::new("Walkthrough `steps` must be a non-empty array"))?;

    let mut seen_ids = HashSet::new();
    for (idx, step) in steps.iter().enumerate() {
        validate_step(step, idx + 1, standalone, &mut seen_ids)?;
    }

    Ok(())
}

fn validate_step(
    value: &Value,
    index: usize,
    standalone: bool,
    seen_ids: &mut HashSet<String>,
) -> Result<(), WalkthroughValidationError> {
    let obj = value
        .as_object()
        .ok_or_else(|| WalkthroughValidationError::new(format!("Step {index} must be a JSON object")))?;

    if let Some(raw_id) = obj.get("id")
        && !raw_id.is_null()
    {
        let id =
            raw_id.as_str().map(str::trim).filter(|s| !s.is_empty()).ok_or_else(|| {
                WalkthroughValidationError::new(format!("Step {index} `id` must be a non-empty string"))
            })?;
        if !seen_ids.insert(id.to_owned()) {
            return Err(WalkthroughValidationError::new(format!("duplicate Step `id` `{id}`")));
        }
    }

    require_non_empty_string(obj.get("title"), &format!("Step {index} `title`"))?;
    optional_string(obj.get("body"), &format!("Step {index} `body`"))?;

    if let Some(raw_pointers) = obj.get("pointers")
        && !raw_pointers.is_null()
    {
        let pointers = raw_pointers
            .as_array()
            .ok_or_else(|| WalkthroughValidationError::new(format!("Step {index} `pointers` must be an array")))?;
        for (ptr_idx, pointer) in pointers.iter().enumerate() {
            validate_pointer(pointer, index, ptr_idx + 1, standalone)?;
        }
    }

    Ok(())
}

fn validate_pointer(
    value: &Value,
    step_index: usize,
    ptr_index: usize,
    standalone: bool,
) -> Result<(), WalkthroughValidationError> {
    let label = format!("Step {step_index} pointer {ptr_index}");
    let obj =
        value.as_object().ok_or_else(|| WalkthroughValidationError::new(format!("{label} must be a JSON object")))?;

    let kind = obj
        .get("kind")
        .and_then(Value::as_str)
        .ok_or_else(|| WalkthroughValidationError::new(format!("{label} `kind` must be \"file\" or \"diff\"")))?;
    match (kind, standalone) {
        ("file", _) | ("diff", false) => {}
        ("diff", true) => {
            return Err(WalkthroughValidationError::new(format!(
                "{label} `kind` \"diff\" is only allowed in Review Walkthroughs"
            )));
        }
        _ => {
            return Err(WalkthroughValidationError::new(format!("{label} `kind` must be \"file\" or \"diff\"")));
        }
    }

    let path = require_non_empty_string(obj.get("path"), &format!("{label} `path`"))?;
    let parsed_path = Path::new(path);
    if parsed_path.is_absolute() {
        return Err(WalkthroughValidationError::new(format!("{label} `path` must be relative to the repository")));
    }
    if parsed_path.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err(WalkthroughValidationError::new(format!("{label} `path` must not contain `..`")));
    }

    let start_line = obj.get("start_line").and_then(Value::as_u64);
    let end_line = obj.get("end_line").and_then(Value::as_u64);
    match (start_line, end_line) {
        (Some(s), Some(e)) if s >= 1 && e >= s => {}
        _ => {
            return Err(WalkthroughValidationError::new(format!(
                "{label} line range must be 1-based inclusive integers with start_line <= end_line"
            )));
        }
    }

    if let Some(side) = obj.get("side")
        && !side.is_null()
    {
        if kind != "diff" {
            return Err(WalkthroughValidationError::new(format!("{label} `side` is only valid for \"diff\" pointers")));
        }
        match side.as_str() {
            Some("old" | "new") => {}
            _ => {
                return Err(WalkthroughValidationError::new(format!("{label} `side` must be \"old\" or \"new\"")));
            }
        }
    }

    optional_string(obj.get("caption"), &format!("{label} `caption`"))?;
    Ok(())
}

fn require_non_empty_string<'a>(value: Option<&'a Value>, label: &str) -> Result<&'a str, WalkthroughValidationError> {
    value
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| WalkthroughValidationError::new(format!("{label} must be a non-empty string")))
}

fn optional_string(value: Option<&Value>, label: &str) -> Result<(), WalkthroughValidationError> {
    match value {
        None | Some(Value::Null) | Some(Value::String(_)) => Ok(()),
        Some(_) => Err(WalkthroughValidationError::new(format!("{label} must be a string"))),
    }
}
