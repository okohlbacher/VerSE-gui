//! Finding the VerSE tool and probing it: version, path, ONNX support, its environment.

use super::*;
use std::ffi::OsStr;
use std::fs;
use verse_desktop_lib::args::with_idxml_option;
use verse_desktop_lib::tool;

fn executable(dir: &TempDir, relative: &str) -> PathBuf {
    let path = dir.write(relative, "#!/bin/sh\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).unwrap();
    }
    path
}

#[test]
fn the_tool_is_found_through_verse_bin_then_the_bundle_then_path() {
    let dir = TempDir::new("resolve");
    let env_bin = executable(&dir, "env/VerSE");
    let bundled = executable(&dir, &format!("res/resources/verse/bin/{}", tool::EXE));
    let on_path = executable(&dir, &format!("pathdir/{}", tool::EXE));
    let res = dir.path().join("res");
    let path_var = OsString::from(dir.path().join("pathdir"));

    let all = |bin: Option<&Path>| {
        tool::resolve_with(bin.map(Path::as_os_str), Some(&res), Some(&path_var))
    };
    assert_eq!(all(Some(&env_bin)).unwrap(), env_bin);
    assert_eq!(all(None).unwrap(), bundled);
    fs::remove_file(&bundled).unwrap();
    assert_eq!(all(None).unwrap(), on_path);
    fs::remove_file(&on_path).unwrap();
    let err = all(None).unwrap_err();
    assert!(err.contains("VerSE"), "{err}");

    // a VERSE_BIN that does not exist is an error, not a reason to look elsewhere
    let err = tool::resolve_with(
        Some(OsStr::new("/nonexistent/VerSE")),
        Some(&res),
        Some(&path_var),
    )
    .unwrap_err();
    assert!(
        err.contains("VERSE_BIN") && err.contains("/nonexistent/VerSE"),
        "{err}"
    );
}

/// macOS: Tauri names no resource folder when the app's path goes through a symbolic link; the app then
/// takes the Resources folder of the bundle its executable really is in.
#[cfg(unix)]
#[test]
fn the_resources_of_an_app_bundle_are_found_through_a_link() {
    let dir = TempDir::new("bundle");
    let exe = executable(&dir, "real/VerSE.app/Contents/MacOS/verse-desktop");
    dir.write(
        "real/VerSE.app/Contents/Resources/resources/verse/build.json",
        "{}",
    );
    let resources = dir
        .path()
        .join("real/VerSE.app/Contents/Resources")
        .canonicalize()
        .unwrap();
    assert_eq!(tool::bundle_resources(&exe), Some(resources.clone()));
    // the app through a linked folder, and as a linked bundle
    std::os::unix::fs::symlink(dir.path().join("real"), dir.path().join("linked")).unwrap();
    std::os::unix::fs::symlink(
        dir.path().join("real/VerSE.app"),
        dir.path().join("Linked.app"),
    )
    .unwrap();
    for through in [
        "linked/VerSE.app/Contents/MacOS/verse-desktop",
        "Linked.app/Contents/MacOS/verse-desktop",
    ] {
        assert_eq!(
            tool::bundle_resources(&dir.path().join(through)),
            Some(resources.clone()),
            "{through}"
        );
    }
    // not in a bundle: no Resources folder, none
    let loose = executable(&dir, "bin/verse-desktop");
    assert_eq!(tool::bundle_resources(&loose), None);
    assert_eq!(tool::bundle_resources(&dir.path().join("nothing")), None);
}

#[test]
fn the_tools_version_is_read_from_its_help() {
    let help = "VerSE -- Annotates bottom-up MS/MS spectra using VerSE.\nFull documentation: http://x\nVersion: 3.7.0-pre-exported-20261020 Oct 20 2026, 22:16:02\nTo cite OpenMS:\n";
    assert_eq!(
        tool::parse_version(help).as_deref(),
        Some("3.7.0-pre-exported-20261020")
    );
    assert_eq!(tool::parse_version("nothing"), None);
}

/// A one-input search's idXML goes by the option the tool lists: `-out`, or `-out_idxml` for a ProSE older than
/// OpenMS 3.7 (whose help lists that and no `-out`); the command line then has that option in place of `-out`.
#[test]
fn a_one_input_searchs_idxml_takes_the_option_the_tool_lists() {
    let new = "Options (mandatory options marked with '*'):\n  -in <files>*        Input files\n  -out <file>         Output idXML\n  -out_qpx <dir>      QPX\n";
    let old = "Options (mandatory options marked with '*'):\n  -in <files>*        Input files\n  -out_idxml <file>   Output idXML\n  -out_qpx <dir>      QPX\n";
    assert_eq!(tool::idxml_option(new), "-out");
    assert_eq!(tool::idxml_option(old), "-out_idxml");
    assert_eq!(tool::idxml_option("Version: 9.9.9"), "-out");
    let i = inputs();
    let out = i.dir.path().join("o");
    let args = with_idxml_option(
        args_of(&request(&[&i.mzml], &i.fasta, false, json!({})), &out),
        "-out_idxml",
    );
    assert_eq!(
        values_of(&args, "-out_idxml"),
        vec![out.join("search.idXML").into_os_string()]
    );
    assert!(!has(&args, "-out"));
    // the fake tool lists neither: `-out`
    assert_eq!(tool::idxml_option_of(&fake_verse()), "-out");
}

/// `tool::probe` of a script this test process has just written. Another test's child, forked while the script was
/// open for writing, holds that descriptor until its own exec; meanwhile exec of the script fails with ETXTBSY ("Text
/// file busy", os error 26). A test-only race (the app never runs a file it wrote): retried for up to 2 s.
fn probe_written_script(script: &Path) -> Result<tool::ToolInfo, String> {
    let mut result = tool::probe(script);
    for _ in 0..100 {
        match &result {
            Err(e) if e.contains("os error 26") => {
                std::thread::sleep(std::time::Duration::from_millis(20));
                result = tool::probe(script);
            }
            _ => break,
        }
    }
    result
}

#[test]
fn probing_a_tool_reports_its_version_path_and_onnx_support() {
    let dir = TempDir::new("probe");
    // a script on Unix; on Windows the fake tool, which answers --helphelp (what probe asks) the same way
    #[cfg(unix)]
    let script = executable(&dir, "VerSE");
    #[cfg(unix)]
    fs::write(&script, "#!/bin/sh\necho 'Version: 9.9.9 Oct 20 2026'\n").unwrap();
    #[cfg(not(unix))]
    let script = fake_verse_exe();
    let info = probe_written_script(&script).unwrap();
    assert_eq!(info.version, "9.9.9");
    assert_eq!(info.path, script.to_string_lossy());
    assert!(!info.onnx, "a tool without a build manifest has no ONNX");
    assert_eq!(info.gpu, None);
    assert!(tool::probe(&dir.path().join("none")).is_err());
}

#[test]
fn the_gpu_backend_comes_from_the_bundles_manifest() {
    let dir = TempDir::new("gpu");
    let bin = executable(&dir, "verse/bin/VerSE");
    assert_eq!(tool::gpu_backend(&bin), None);
    for (gpu, expected) in [
        (json!("cuda"), Some("cuda")),
        (json!("metal"), Some("metal")),
        (json!(null), None),
        (json!("other"), None),
    ] {
        dir.write(
            "verse/build.json",
            &json!({ "tool": "VerSE", "withOnnx": true, "models": [], "gpu": gpu }).to_string(),
        );
        assert_eq!(tool::gpu_backend(&bin).as_deref(), expected);
    }
    // a bundle made before the field
    dir.write("verse/build.json", r#"{"withOnnx": true, "models": []}"#);
    assert_eq!(tool::gpu_backend(&bin), None);
}

#[test]
fn onnx_support_comes_from_the_bundles_manifest_and_its_models() {
    let dir = TempDir::new("onnx");
    let bin = executable(&dir, "verse/bin/VerSE");
    let models = [
        "share/OpenMS/models/peptdeep_ms2_dynamic.onnx",
        "share/OpenMS/models/peptdeep_rt_dynamic.onnx",
    ];
    let manifest = |with_onnx: bool| {
        dir.write(
            "verse/build.json",
            &serde_json::json!({ "tool": "VerSE", "withOnnx": with_onnx, "models": models })
                .to_string(),
        );
    };

    // no manifest (a tool from a build tree or the PATH): no ONNX, whatever it links
    assert!(!tool::has_onnx(&bin));
    // a build with ONNX, but the models are missing
    manifest(true);
    assert!(!tool::has_onnx(&bin));
    for model in models {
        dir.write(&format!("verse/{model}"), "onnx");
    }
    assert!(tool::has_onnx(&bin));
    // one model gone
    fs::remove_file(dir.path().join("verse").join(models[1])).unwrap();
    assert!(!tool::has_onnx(&bin));
    dir.write(&format!("verse/{}", models[1]), "onnx");
    // a build without ONNX, models or not
    manifest(false);
    assert!(!tool::has_onnx(&bin));
    // a manifest that names no models, or cannot be read
    dir.write("verse/build.json", r#"{"withOnnx": true, "models": []}"#);
    assert!(!tool::has_onnx(&bin));
    dir.write("verse/build.json", "not json");
    assert!(!tool::has_onnx(&bin));
    // a model path that leaves the bundle does not count
    dir.write("outside.onnx", "onnx");
    dir.write(
        "verse/build.json",
        r#"{"withOnnx": true, "models": ["../outside.onnx"]}"#,
    );
    assert!(!tool::has_onnx(&bin));
}

#[test]
fn the_tool_runs_with_one_blas_thread_unless_set() {
    let cmd = tool::command_with(Path::new("/x/VerSE"), None);
    let env: Vec<_> = cmd.get_envs().collect();
    assert!(env.contains(&(OsStr::new("OPENBLAS_NUM_THREADS"), Some(OsStr::new("1")))));
    let cmd = tool::command_with(Path::new("/x/VerSE"), Some(OsString::from("4")));
    assert!(
        cmd.get_envs().all(|(k, _)| k != "OPENBLAS_NUM_THREADS"),
        "the user's value stays"
    );
    // macOS: the loader's search variables never reach the bundled tool
    for name in tool::LOADER_VARIABLES {
        let removed = cmd.get_envs().any(|(k, v)| k == *name && v.is_none());
        assert_eq!(removed, cfg!(target_os = "macos"), "{name}");
    }
}

#[test]
fn idle_openmp_threads_of_the_tool_sleep_on_windows_unless_set() {
    let cmd = tool::command_with(Path::new("/x/VerSE"), None);
    let set = cmd
        .get_envs()
        .find(|(k, _)| *k == "OMP_WAIT_POLICY")
        .and_then(|(_, v)| v);
    // (a value of the user's environment is inherited, not set)
    let by_the_app = cfg!(windows) && std::env::var_os("OMP_WAIT_POLICY").is_none();
    assert_eq!(set, by_the_app.then_some(OsStr::new("PASSIVE")));
}

#[test]
fn the_tool_runs_on_its_bundled_dotnet_if_it_has_one() {
    let dir = TempDir::new("dotnet");
    let tool_path = dir.write("verse/bin/VerSE", "");
    let dotnet_root = |cmd: &std::process::Command| {
        cmd.get_envs()
            .find(|(k, _)| *k == "DOTNET_ROOT")
            .map(|(_, v)| v.map(PathBuf::from))
    };
    // no bundled runtime: DOTNET_ROOT is left as it is (a system .NET is found by the Thermo bridge)
    assert_eq!(tool::bundled_dotnet(&tool_path), None);
    assert_eq!(dotnet_root(&tool::command_with(&tool_path, None)), None);
    // a folder without host/fxr is no runtime
    fs::create_dir_all(dir.path().join("verse/dotnet/shared")).unwrap();
    assert_eq!(tool::bundled_dotnet(&tool_path), None);
    fs::create_dir_all(dir.path().join("verse/dotnet/host/fxr/10.0.14")).unwrap();
    let root = dir.path().join("verse/dotnet");
    assert_eq!(tool::bundled_dotnet(&tool_path), Some(root.clone()));
    assert_eq!(
        dotnet_root(&tool::command_with(&tool_path, None)),
        Some(Some(root))
    );
}

#[test]
fn the_tool_never_runs_the_update_check_of_openms() {
    for openblas in [None, Some(OsString::from("4"))] {
        let cmd = tool::command_with(Path::new("/x/VerSE"), openblas);
        let set: Vec<_> = cmd
            .get_envs()
            .filter(|(k, _)| *k == "OPENMS_DISABLE_UPDATE_CHECK")
            .collect();
        // set explicitly, so a user's OPENMS_DISABLE_UPDATE_CHECK=OFF (which turns the check on) is replaced
        assert_eq!(
            set,
            vec![(
                OsStr::new("OPENMS_DISABLE_UPDATE_CHECK"),
                Some(OsStr::new("ON"))
            )]
        );
    }
    assert_eq!(tool::NO_UPDATE_CHECK, ("OPENMS_DISABLE_UPDATE_CHECK", "ON"));
}
