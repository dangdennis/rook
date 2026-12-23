use std::{env, path::PathBuf, process::Command};

pub fn link(root: &str, workflow: &str) {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join(root)
        .canonicalize()
        .unwrap();
    cc::Build::new()
        .file(root.join("platforms/common/roc_runtime.c"))
        .compile("rook_runtime");

    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    println!(
        "cargo:rerun-if-changed={}",
        root.join("platforms/web/dbos/linear").display()
    );
    println!("cargo:rerun-if-changed={}", root.join(workflow).display());
    let ok = Command::new(
        env::var_os("ROCKY_ROC")
            .map(PathBuf::from)
            .unwrap_or_else(|| root.join("scripts/roc")),
    )
    .current_dir(&root)
    .args(["build", "--no-cache"])
    .arg(root.join(workflow).join("main.roc"))
    .arg(format!("--output={}", out.join("libworkflow.a").display()))
    .status()
    .expect("run Rook's pinned Roc");
    assert!(ok.success(), "Roc workflow build failed");
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static:+whole-archive=workflow");
}
