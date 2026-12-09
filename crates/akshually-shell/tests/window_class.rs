//! The Window's class on Linux: GTK derives the Wayland app id and the X11 class from the program's name.
#![cfg(target_os = "linux")]

#[test]
fn the_window_presents_the_class_of_the_desktop_entry() {
    akshually_shell::present_window_class();

    assert_eq!(gtk::glib::prgname().as_deref(), Some("akshually"));
}
