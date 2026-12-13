use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::Command;

#[test]
fn cold_show_opens_the_helpers_bundle_by_path() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    assert!(temp.status.success());
    let root = Path::new(std::str::from_utf8(&temp.stdout).unwrap().trim());
    let app = root.join("Custom Install/Zwei.app");
    let helper = app.join("Contents/Helpers/zwei");
    fs::create_dir_all(helper.parent().unwrap()).unwrap();
    fs::create_dir_all(app.join("Contents/MacOS")).unwrap();
    fs::write(app.join("Contents/MacOS/Zwei"), []).unwrap();
    fs::copy(env!("CARGO_BIN_EXE_zwei"), &helper).unwrap();
    fs::write(app.join("Contents/Info.plist"), r#"<?xml version="1.0"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>net.computatorium.zwei</string></dict></plist>"#).unwrap();
    let open = root.join("open");
    fs::write(
        &open,
        "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$OPEN_ARGS\"\nexit 1\n",
    )
    .unwrap();
    fs::set_permissions(&open, fs::Permissions::from_mode(0o755)).unwrap();
    let args = root.join("args");
    let result = Command::new(helper)
        .arg("show")
        .env("PATH", root)
        .env("OPEN_ARGS", &args)
        .env("HOME", root)
        .env("ZWEI_CONFIG_DIR", root.join("config"))
        .env("ZWEI_DATA_DIR", root.join("data"))
        .output()
        .unwrap();
    let actual = fs::read_to_string(args).unwrap();
    let expected = format!("-g\n{}\n", app.canonicalize().unwrap().display());
    fs::remove_dir_all(root).unwrap();
    assert!(!result.status.success());
    assert_eq!(actual, expected);
}
