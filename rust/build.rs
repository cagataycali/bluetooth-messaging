//! Cargo packages the shared C core as ordinary files under core/.
use std::path::{Path, PathBuf};

fn main() {
    let here = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap());
    let bundled = here.join("core");
    // A Git checkout without symlink support can still use the shared sources directly.
    let core = if bundled.join("include/btm.h").exists() { bundled } else { here.join("../core") };

    let mut sources = c_files(&core.join("src"), "btm");
    sources.extend(c_files(&core.join("src/monocypher"), "monocypher"));
    sources.push(here.join("src/layout.c"));
    cc::Build::new().files(sources).include(core.join("include")).std("c99").compile("btm");

    println!("cargo::rerun-if-changed=src/layout.c");
    println!("cargo::rerun-if-changed={}", core.join("src").display());
    println!("cargo::rerun-if-changed={}", core.join("include").display());
    if std::env::var("CARGO_CFG_TARGET_FAMILY").as_deref() == Ok("unix") {
        println!("cargo::rustc-link-lib=m");
    }
}

fn c_files(folder: &Path, prefix: &str) -> Vec<PathBuf> {
    let entries = std::fs::read_dir(folder).unwrap_or_else(|e| panic!("{}: {e}", folder.display()));
    let mut files: Vec<_> = entries
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|x| x == "c"))
        .filter(|p| p.file_name().unwrap().to_string_lossy().starts_with(prefix))
        .collect();
    files.sort();
    files
}
