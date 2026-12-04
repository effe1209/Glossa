//! No memory is left behind by the ABI. The test binary counts every byte the process holds
//! (a counting allocator), runs thousands of full cycles through the `gt_*` functions, and
//! checks the count did not climb. A buffer that is not freed is the first thing it catches.
//! It is alone in this binary so nothing else allocates while it measures.

use std::alloc::{GlobalAlloc, Layout, System};
use std::ptr;
use std::sync::atomic::{AtomicIsize, Ordering};

use glossa_typst_core::ffi::*;

struct Counting;

static LIVE: AtomicIsize = AtomicIsize::new(0);

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let p = System.alloc(layout);
        if !p.is_null() {
            LIVE.fetch_add(layout.size() as isize, Ordering::Relaxed);
        }
        p
    }
    unsafe fn dealloc(&self, p: *mut u8, layout: Layout) {
        System.dealloc(p, layout);
        LIVE.fetch_sub(layout.size() as isize, Ordering::Relaxed);
    }
    unsafe fn realloc(&self, p: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let q = System.realloc(p, layout, new_size);
        if !q.is_null() {
            LIVE.fetch_add(new_size as isize - layout.size() as isize, Ordering::Relaxed);
        }
        q
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

/// One of everything the ABI hands out: a compile (a PDF, diagnostics), a jump each way,
/// a highlight, a failing call, a world and an engine made and freed.
fn cycle(dir: &str, round: usize) {
    unsafe {
        let engine = gt_engine_new();
        let mut world = ptr::null_mut();
        let made = gt_world_new(engine, dir.as_ptr(), dir.len(), b"main.typ".as_ptr(), 8, &mut world);
        assert_eq!(made.status, GT_OK);
        gt_result_free(made);

        // The same text every round: only a leak can make the count climb, not a growing cache.
        let source = format!("#set page(width: 10cm, height: 6cm)\nRound text {}\n", round % 3);
        gt_result_free(gt_world_set_overlay(world, b"main.typ".as_ptr(), 8, source.as_ptr(), source.len()));
        let out = gt_world_compile(world, round as u64);
        assert_eq!(out.status, GT_OK);
        gt_compile_output_free(out);

        gt_result_free(gt_world_jump_from_cursor(world, b"main.typ".as_ptr(), 8, 40));
        gt_result_free(gt_world_jump_from_click(world, 1, 30.0, 40.0));
        gt_result_free(gt_world_complete(world, b"main.typ".as_ptr(), 8, 20, 0));
        gt_compile_output_free(gt_world_export_pdf(world, round as u64, GT_PDF_STANDARD_A_2B));
        gt_result_free(gt_highlight(source.as_ptr(), source.len()));
        gt_result_free(gt_highlight_range(source.as_ptr(), source.len(), 0, 10));

        // A failing document, and a refused call: their buffers must be freed too.
        gt_result_free(gt_world_set_overlay(world, b"main.typ".as_ptr(), 8, b"#let x = (1,".as_ptr(), 12));
        let failed = gt_world_compile(world, 0);
        assert_eq!(failed.status, GT_ERR_COMPILE);
        gt_compile_output_free(failed);
        gt_result_free(gt_world_set_main(world, b"../no".as_ptr(), 5));

        gt_world_free(world);
        gt_engine_free(engine);
        gt_evict(0);
    }
}

#[test]
fn a_thousand_full_cycles_leave_no_memory_behind() {
    let dir = std::env::temp_dir().join(format!("glossa-typst-leak-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let dir_text = dir.canonicalize().unwrap().to_str().unwrap().to_string();

    // Warm up: thread-local and one-time state (fonts, caches) is allocated once, not leaked.
    for round in 0..30 {
        cycle(&dir_text, round);
    }
    let before = LIVE.load(Ordering::Relaxed);
    for round in 0..1000 {
        cycle(&dir_text, round);
    }
    let after = LIVE.load(Ordering::Relaxed);
    let _ = std::fs::remove_dir_all(&dir);

    // One leaked PDF is several KB, so a buffer missed in each cycle would be megabytes here.
    let growth = after - before;
    assert!(growth < 512 * 1024, "{growth} bytes more live after 1000 cycles");
}
