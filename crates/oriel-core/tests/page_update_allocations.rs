//! Allocation requests on the public page-update caller's thread, including reallocations.
use oriel_core::{Core, PageUpdate};
use serde_json::{json, Value};
use std::{
    alloc::{GlobalAlloc, Layout, System},
    cell::Cell,
    fs,
    hint::black_box,
    path::PathBuf,
};
use uuid::Uuid;

#[derive(Clone, Copy, Default, Debug)]
struct Counts {
    requests: usize,
    bytes: usize,
}

thread_local! {
    static COUNTS: Cell<Option<Counts>> = const { Cell::new(None) };
}

fn record(bytes: usize) {
    let _ = COUNTS.try_with(|cell| {
        if let Some(mut count) = cell.get() {
            count.requests = count.requests.saturating_add(1);
            count.bytes = count.bytes.saturating_add(bytes);
            cell.set(Some(count));
        }
    });
}

struct Allocator;

#[global_allocator]
static ALLOCATOR: Allocator = Allocator;

// SAFETY: forward each unchanged layout and pointer to System. The thread-local
// counter uses no allocator, destructor or lock, including during TLS teardown.
unsafe impl GlobalAlloc for Allocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        record(layout.size());
        unsafe { System.alloc(layout) }
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        record(layout.size());
        unsafe { System.alloc_zeroed(layout) }
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        record(size);
        unsafe { System.realloc(ptr, layout, size) }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn measure<T>(operation: impl FnOnce() -> T) -> (T, Counts) {
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            COUNTS.with(|c| c.set(None));
        }
    }
    COUNTS.with(|c| assert!(c.replace(Some(Counts::default())).is_none()));
    let _reset = Reset;
    let result = operation();
    (result, COUNTS.with(|c| c.get().unwrap()))
}

fn update(
    core: &mut Core,
    input: Value,
    expected: Option<(&str, &str, Value)>,
    name: &str,
    limit: (usize, usize),
) {
    let (matches, count) = measure(|| {
        let publication = black_box(core.dispatch_page_update(input, "").unwrap());
        match (&publication, expected.as_ref()) {
            (PageUpdate::Unchanged, None) => true,
            (PageUpdate::Local(patch), Some((id, key, value))) => {
                patch["tab"]["id"] == *id && patch["tab"][*key] == *value
            }
            _ => false,
        }
    });
    eprintln!("{name}: {} requests, {} bytes", count.requests, count.bytes);
    assert!(matches, "incorrect publication for {name}");
    assert!(
        count.requests <= limit.0 && count.bytes <= limit.1,
        "{name}: {count:?}"
    );
}

fn visit(id: &str, n: usize) -> Value {
    json!({"id":id,"url":format!("https://visit.test/{n}"),"title":"Visit","loading":false,"visited":true})
}

fn history(core: &mut Core) -> Value {
    let mut view = core.dispatch("route", json!({"route":"history"})).unwrap();
    let browser = core.dispatch("route", json!({"route":"browser"})).unwrap();
    assert_eq!(browser["route"], "browser");
    view["history"].take()
}

struct Store(PathBuf);
impl Drop for Store {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn page_update_allocation_budgets() {
    let size = black_box(512);
    let (_, control) = measure(|| drop(black_box(vec![0u8; size])));
    assert!(control.requests >= 1 && control.bytes >= size);
    let store = Store(std::env::temp_dir().join(format!("oriel-allocation-{}", Uuid::new_v4())));
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(&store.0).unwrap();
    let mut core = Core::load(store.0.clone()).unwrap();
    for n in core.snapshot()["tabs"].as_array().unwrap().len()..160 {
        core.dispatch("new_tab", json!({"url":format!("https://tab.test/{n}")}))
            .unwrap();
    }
    let snapshot = core.snapshot();
    assert_eq!(snapshot["tabs"].as_array().unwrap().len(), 160);
    assert_eq!(snapshot["route"], "browser");
    assert_eq!(snapshot["notice"], "");
    let target = snapshot["tabs"][1]["id"].as_str().unwrap();
    let writer = snapshot["tabs"][2]["id"].as_str().unwrap();
    core.dispatch_page_update(json!({"id":target,"title":"Warm","loading":false}), "")
        .unwrap();
    let (_, full) = measure(|| drop(black_box(core.snapshot())));
    eprintln!(
        "full snapshot calibration: {} requests, {} bytes",
        full.requests, full.bytes
    );
    for _ in 0..4 {
        update(
            &mut core,
            json!({"id":target,"title":"Warm"}),
            None,
            "unchanged",
            (0, 0),
        );
    }
    for (title, loading) in [("Short A", true), ("Short B", false)].repeat(2) {
        update(
            &mut core,
            json!({"id":target,"title":title}),
            Some((target, "title", json!(title))),
            "short title",
            (128, 32768),
        );
        update(
            &mut core,
            json!({"id":target,"loading":loading}),
            Some((target, "loading", json!(loading))),
            "loading",
            (128, 32768),
        );
    }
    for n in 0..3000 {
        core.dispatch_page_update(visit(if n == 1 { target } else { writer }, n), "")
            .unwrap();
    }
    let before = history(&mut core);
    let old = before.as_array().unwrap();
    assert_eq!(old.len(), 3000);
    assert_eq!(old[2998]["url"], "https://visit.test/1");
    assert_eq!(old[2999]["url"], "https://visit.test/0");
    update(
        &mut core,
        visit(writer, 3000),
        Some((writer, "url", json!("https://visit.test/3000"))),
        "history insertion",
        (256, 192 * 1024),
    );
    let inserted = history(&mut core);
    let after = inserted.as_array().unwrap();
    assert_eq!(after.len(), 3000);
    assert_eq!(after[0]["url"], "https://visit.test/3000");
    assert_eq!(after[1..], old[..2999]);
    update(
        &mut core,
        json!({"id":target,"title":"Corrected"}),
        Some((target, "title", json!("Corrected"))),
        "late correction",
        (256, 192 * 1024),
    );
    let corrected = history(&mut core);
    let final_visits = corrected.as_array().unwrap();
    assert_eq!(final_visits.len(), 3000);
    assert_eq!(final_visits[..2999], after[..2999]);
    assert_eq!(final_visits[2999]["id"], after[2999]["id"]);
    assert_eq!(final_visits[2999]["url"], "https://visit.test/1");
    assert_eq!(final_visits[2999]["title"], "Corrected");
    core.flush().unwrap();
}
