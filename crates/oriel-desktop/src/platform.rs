#[cxx_qt::bridge(namespace = "oriel::platform")]
pub mod ffi {
    unsafe extern "C++" {
        include!("oriel-desktop/include/platform.h");
        #[namespace = ""]
        type QQmlApplicationEngine = cxx_qt_lib::QQmlApplicationEngine;

        fn prepare_application();
        fn remember_master_password(profile: &str, password: &str) -> bool;
        fn read_master_password(profile: &str) -> String;
        fn forget_master_password(profile: &str) -> bool;
        fn configure_application();
        fn play_ui_sound();
        fn has_root_objects(engine: &QQmlApplicationEngine) -> bool;
        fn install_lifecycle_hooks(engine: &QQmlApplicationEngine);
    }
}
