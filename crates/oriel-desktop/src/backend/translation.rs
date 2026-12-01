//! Offline translation service lifecycle and cancellation.

use super::ffi;
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::QString;
use oriel_translation::TranslationService;
use serde_json::json;
use std::{
    path::PathBuf,
    pin::Pin,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};

impl ffi::BrowserBackend {
    pub fn translation_capture_script(&self) -> QString {
        QString::from(concat!(
            include_str!("../page_text.js"),
            "\nwindow.__orielPageTranslation.capture()"
        ))
    }

    pub fn prepare_translation(
        mut self: Pin<&mut Self>,
        from: &QString,
        to: &QString,
        allow_download: bool,
        request_id: &QString,
    ) {
        let id = request_id.to_string();
        if self.rust().translation_preparing {
            self.translation_result(
                QString::from(id),
                QString::from(
                    json!({"status":"error","error":"Trwa przygotowywanie tłumacza."}).to_string(),
                ),
            );
            return;
        }
        if !*self.ready() || id.len() > 128 {
            return;
        }
        let from = from.to_string();
        let to = to.to_string();
        let cache = PathBuf::from(self.storage_root().to_string()).join("translation-models");
        let shared = self.rust().translator.clone();
        let qt_thread = self.qt_thread();
        let cancel = Arc::new(AtomicBool::new(false));
        self.as_mut().rust_mut().translation_cancel = cancel.clone();
        self.as_mut().rust_mut().translation_request_id = id.clone();
        self.as_mut().rust_mut().translation_preparing = true;
        let spawn = std::thread::Builder::new()
            .name("oriel-language-packs".into())
            .spawn(move || {
                let outcome = (|| {
                    let service = {
                        let mut guard = shared
                            .lock()
                            .map_err(|_| "Tłumacz jest niedostępny.".to_owned())?;
                        if guard.is_none() {
                            *guard = Some(Arc::new(TranslationService::start(cache)?));
                        }
                        guard.as_ref().unwrap().clone()
                    };
                    let result =
                        service.prepare_cancellable(&from, &to, allow_download, &cancel)?;
                    Ok::<_, String>((service.endpoint(), result))
                })();
                let _ = qt_thread.queue(move |mut backend| {
                    backend.as_mut().rust_mut().translation_preparing = false;
                    backend.as_mut().rust_mut().translation_request_id.clear();
                    if *backend.closing() {
                        return;
                    }
                    let result = match outcome {
                        Ok((endpoint, result)) => {
                            backend
                                .as_mut()
                                .set_translation_endpoint(QString::from(endpoint));
                            result
                        }
                        Err(error) => json!({"status":"error","error":error}),
                    };
                    backend
                        .translation_result(QString::from(id), QString::from(result.to_string()));
                });
            });
        if let Err(error) = spawn {
            self.as_mut().rust_mut().translation_preparing = false;
            self.as_mut().rust_mut().translation_request_id.clear();
            self.translation_result(
                request_id.clone(),
                QString::from(json!({"status":"error","error":error.to_string()}).to_string()),
            );
        }
    }

    pub fn cancel_translation(self: Pin<&mut Self>, request_id: &QString) {
        if self.rust().translation_request_id == request_id.to_string() {
            self.rust()
                .translation_cancel
                .store(true, Ordering::Release);
        }
    }
}
