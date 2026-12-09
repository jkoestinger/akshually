//! Doing what the backend asks of the shell: desktop notifications, raising the Window,
//! installing an Update, and restarting into it.

use std::sync::Arc;

use akshually_core::Paths;

use crate::link::{Link, LinkError, Report, Request, report};
use crate::updates::Updates;

/// What only the desktop can do, which the shell's `main` implements with the Window and the OS.
pub trait Desktop: Send + Sync + 'static {
    /// Whether the Window has the focus.
    fn focused(&self) -> bool;
    /// Shows a desktop notification.
    fn notify(&self, title: &str, body: &str);
    /// Restarts the app as the installed binary.
    fn restart(&self);
    /// Brings the Window up, focused; `activation_token` is the XDG activation token of the launch
    /// that asked, which lets a Wayland compositor allow the focus.
    fn show(&self, activation_token: Option<&str>);
}

/// Attaches to the backend of `paths` and does what it asks until it hangs up: a notification
/// only while the Window is unfocused, an install on a thread of its own (it downloads), and a
/// restart.
pub fn serve(paths: &Paths, token: &str, updates: Arc<Updates>, desktop: Arc<dyn Desktop>) -> Result<(), LinkError> {
    let mut link = Link::attach(paths, token)?;
    while let Some(request) = link.next_request()? {
        match request {
            Request::Notify { title, body } => {
                if !desktop.focused() {
                    desktop.notify(&title, &body);
                }
            }
            Request::Install => {
                let (paths, updates) = (paths.clone(), updates.clone());
                std::thread::spawn(move || install(&paths, &updates));
            }
            Request::Restart => desktop.restart(),
            Request::Show { activation_token } => desktop.show(activation_token.as_deref()),
        }
    }
    Ok(())
}

/// Installs the Update and tells the backend how it went.
fn install(paths: &Paths, updates: &Updates) {
    let outcome = match updates.install() {
        Ok(version) => Report::Installed(version.to_string()),
        Err(error) => Report::Failed(error.to_string()),
    };
    if let Err(error) = report(paths, &outcome) {
        eprintln!("akshually: can't tell the backend how the Update went: {error:#}");
    }
}
