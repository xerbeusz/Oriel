use std::{env, fs, path::PathBuf};

fn main() {
    let source = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap())
        .join("../../crates/oriel-desktop/src/services.rs");
    println!("cargo:rerun-if-changed={}", source.display());
    let text = fs::read_to_string(source).expect("read production services.rs");
    let begin = text
        .find("pub(crate) fn erase_secrets(value: &mut Value) {")
        .expect("production erase_secrets helper exists");
    let end = text[begin..]
        .find("\n}\n")
        .map(|offset| begin + offset + 3)
        .expect("production erase_secrets helper has a complete body");
    let generated = format!(
        "use serde_json::Value;\nuse zeroize::Zeroize;\n{}\n",
        &text[begin..end]
    );
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("production_secrets.rs"),
        generated,
    )
    .expect("write production helper for the probe");
}
