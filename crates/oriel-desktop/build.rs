use cxx_qt_build::{CxxQtBuilder, QResource, QResources, QmlModule};
use qt_build_utils::QResourceFile;
use std::{
    env, fs,
    path::{Path, PathBuf},
};

fn files_below(directory: &Path) -> Vec<PathBuf> {
    let mut files = Vec::new();
    if !directory.exists() {
        return files;
    }
    for entry in fs::read_dir(directory).expect("Read application resources") {
        let entry = entry.expect("Read resource entry");
        let path = entry.path();
        let file_type = entry.file_type().expect("Read resource type");
        if file_type.is_dir() {
            files.extend(files_below(&path));
        } else if file_type.is_file() {
            files.push(path);
        }
    }
    files.sort();
    files
}

fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").ok().as_deref() == Some("macos") {
        println!("cargo:rustc-link-arg-bin=oriel-browser=-Wl,-headerpad_max_install_names");
        println!("cargo:rustc-link-arg-bin=oriel-browser=-Wl,-headerpad,0x4000");
    }

    let manifest = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let workspace = manifest.parent().unwrap().parent().unwrap();
    let qml_directory = workspace.join("qml");
    let assets_directory = workspace.join("assets");
    let style_directory = qml_directory.join("styles/OrielCasement");
    println!("cargo:rerun-if-changed={}", qml_directory.display());
    println!("cargo:rerun-if-changed={}", assets_directory.display());
    println!("cargo:rerun-if-changed=include/platform.h");
    println!("cargo:rerun-if-changed=include/appearance_images.h");
    println!("cargo:rerun-if-changed=cpp/platform.cpp");
    println!("cargo:rerun-if-changed=cpp/platform_keychain.cpp");
    println!("cargo:rerun-if-changed=cpp/ui_localization.cpp");
    println!("cargo:rerun-if-changed=include/ui_localization.h");
    println!("cargo:rerun-if-changed=cpp/privacy_shield.cpp");
    println!("cargo:rerun-if-changed=include/privacy_shield.h");
    println!("cargo:rerun-if-changed=include/privacy_rules.h");
    println!("cargo:rerun-if-changed=include/extensions.h");
    println!("cargo:rerun-if-changed=cpp/extensions.cpp");
    println!("cargo:rerun-if-changed=include/macos_lifecycle.h");
    println!("cargo:rerun-if-changed=cpp/macos_lifecycle.mm");
    println!("cargo:rerun-if-changed=cpp/ui_sound.mm");

    // Explicit aliases keep resources independent of the checkout and build paths.
    // QML remains part of the same static Oriel.Browser module as the Rust QObject.
    let mut resources = QResource::new().prefix("/qt/qml/Oriel/Browser");
    for file in files_below(&qml_directory)
        .into_iter()
        .chain(files_below(&assets_directory))
    {
        // The isolated offline-translation service embeds this directory itself.
        // Do not duplicate WASM/models into the desktop's QML resource namespace.
        if file.starts_with(assets_directory.join("translation"))
            || file.starts_with(&style_directory)
        {
            continue;
        }
        println!("cargo:rerun-if-changed={}", file.display());
        let alias = file
            .strip_prefix(workspace)
            .unwrap()
            .to_string_lossy()
            .replace('\\', "/");
        resources = resources.file(QResourceFile::new(file).alias(alias));
    }
    assert!(
        qml_directory.join("Main.qml").is_file(),
        "Missing qml/Main.qml"
    );

    let mut casement_style = QResource::new().prefix("/qt/qml/OrielCasement");
    for file in files_below(&style_directory) {
        println!("cargo:rerun-if-changed={}", file.display());
        let alias = file
            .strip_prefix(&style_directory)
            .unwrap()
            .to_string_lossy()
            .replace('\\', "/");
        casement_style = casement_style.file(QResourceFile::new(file).alias(alias));
    }
    let mut builder = CxxQtBuilder::new_qml_module(QmlModule::new("Oriel.Browser").version(1, 0))
        .files(["src/backend.rs", "src/platform.rs"])
        .cpp_file("cpp/platform.cpp")
        .cpp_file("cpp/platform_keychain.cpp")
        .cpp_file("cpp/ui_localization.cpp")
        .cpp_file("include/appearance_images.h")
        .cpp_file("cpp/privacy_shield.cpp")
        .cpp_file("include/privacy_shield.h")
        .cpp_file("cpp/extensions.cpp")
        .cpp_file("include/extensions.h")
        .qt_module("Quick")
        .qt_module("QuickControls2")
        .qt_module("Qml")
        .qt_module("Network")
        .qt_module("WebEngineQuick")
        .qt_module("WebChannel")
        .qt_module("WebEngineCore")
        .qrc_resources(
            QResources::new()
                .resource(resources)
                .resource(casement_style),
        );
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        builder = builder
            .cpp_file("cpp/macos_lifecycle.mm")
            .cpp_file("cpp/ui_sound.mm");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=Foundation");
        println!("cargo:rustc-link-lib=framework=Security");
        println!("cargo:rustc-link-lib=framework=CoreFoundation");
        println!("cargo:rustc-link-lib=dylib=objc");
    }
    builder.build();
}
