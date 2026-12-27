//! Search setups (`<name>.verse-setup.json`): the setup of a search and the state of the app's views as JSON,
//! written and read here for the page (which never names a path), and the list of recent setups in the app's
//! data folder (`recent-setups.json`). The page makes and checks the JSON itself (`src/lib/setup/setup.ts`
//! documents its fields); this side only checks that a file is one by its name and size, so that a stray large file
//! is never read into the page. Not the results archive (`.verse`, a zip of a search: `archive`).

use std::path::{Path, PathBuf};

/// The extension of a setup file.
pub const SETUP_EXTENSION: &str = ".verse-setup.json";
/// That of a setup file of the ProSE app: read, never written (the ProSE app could not open it any more).
const PROSE_SETUP_EXTENSION: &str = ".prose-setup.json";

/// The largest setup file read or written: a setup is a few kilobytes (a thousand inputs with their design
/// fit in well under a megabyte).
pub const MAX_SETUP_BYTES: u64 = 4 * 1024 * 1024;

/// How many recent setups the File menu lists.
pub const MAX_RECENT: usize = 10;

/// The file of the recent setups in the app's data folder.
pub const RECENT_FILE: &str = "recent-setups.json";

/// `path` names a setup file (`.verse-setup.json` or `.prose-setup.json`, in any case).
pub fn is_setup_name(path: &Path) -> bool {
    path.file_name()
        .map(|n| {
            let n = n.to_string_lossy().to_lowercase();
            n.ends_with(SETUP_EXTENSION) || n.ends_with(PROSE_SETUP_EXTENSION)
        })
        .unwrap_or(false)
}

/// `path` names a setup file of the ProSE app (`.prose-setup.json`, in any case): Save leaves it as it is and asks
/// for another file.
pub fn is_prose_setup(path: &Path) -> bool {
    path.file_name().is_some_and(|n| {
        n.to_string_lossy()
            .to_lowercase()
            .ends_with(PROSE_SETUP_EXTENSION)
    })
}

/// The path a setup is written to: `path` with `.verse-setup.json` (the save dialog gives what the user typed:
/// `run`, `run.json`, `run.prose-setup.json` and `run.verse-setup.json` all become `run.verse-setup.json`).
pub fn with_setup_extension(path: &Path) -> PathBuf {
    if is_setup_name(path) && !is_prose_setup(path) {
        return path.to_path_buf();
    }
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let stem = setup_stem(&name);
    let stem = stem
        .strip_suffix(".json")
        .or_else(|| stem.strip_suffix(".JSON"))
        .unwrap_or(stem);
    let stem = if stem.is_empty() { "search" } else { stem };
    path.with_file_name(format!("{stem}{SETUP_EXTENSION}"))
}

/// The text of the setup file at `path`: refused unless it is named as one ([`is_setup_name`]), it is a file of
/// at most [`MAX_SETUP_BYTES`] and it is UTF-8.
pub fn read_setup(path: &Path) -> Result<String, String> {
    let shown = path.display();
    if !is_setup_name(path) {
        return Err(format!(
            "{shown} is not a VerSE setup file (its name does not end with {SETUP_EXTENSION})."
        ));
    }
    let meta = std::fs::metadata(path).map_err(|e| format!("{shown} cannot be read ({e})."))?;
    if !meta.is_file() {
        return Err(format!("{shown} is not a file."));
    }
    if meta.len() > MAX_SETUP_BYTES {
        return Err(format!(
            "{shown} is too large for a setup file ({} bytes; at most {MAX_SETUP_BYTES}).",
            meta.len()
        ));
    }
    let bytes = std::fs::read(path).map_err(|e| format!("{shown} cannot be read ({e})."))?;
    String::from_utf8(bytes).map_err(|_| format!("{shown} is not a text file."))
}

/// Writes `contents` to `path` (with the extension, [`with_setup_extension`]) through a temporary file beside it,
/// so that a failed write leaves the earlier version; -> the path written. More than [`MAX_SETUP_BYTES`] is refused.
pub fn write_setup(path: &Path, contents: &str) -> Result<PathBuf, String> {
    if contents.len() as u64 > MAX_SETUP_BYTES {
        return Err(format!(
            "The setup is too large to save ({} bytes; at most {MAX_SETUP_BYTES}).",
            contents.len()
        ));
    }
    let path = with_setup_extension(path);
    let shown = path.display();
    let partial = path.with_file_name(format!(
        ".{}.partial",
        path.file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default()
    ));
    std::fs::write(&partial, contents).map_err(|e| format!("{shown} cannot be written ({e})."))?;
    if let Err(e) = std::fs::rename(&partial, &path) {
        let _ = std::fs::remove_file(&partial);
        return Err(format!("{shown} cannot be written ({e})."));
    }
    Ok(path)
}

/// The recent setups listed in `dir` (the app's data folder), the latest first; none if the list is missing or
/// broken (it is a convenience).
pub fn recent(dir: &Path) -> Vec<PathBuf> {
    std::fs::read(dir.join(RECENT_FILE))
        .ok()
        .and_then(|b| serde_json::from_slice::<Vec<String>>(&b).ok())
        .unwrap_or_default()
        .into_iter()
        .map(PathBuf::from)
        .filter(|p| p.is_absolute() && is_setup_name(p))
        .take(MAX_RECENT)
        .collect()
}

/// Puts `path` first in the recent setups of `dir` (once; at most [`MAX_RECENT`]); -> the list.
pub fn remember(dir: &Path, path: &Path) -> Vec<PathBuf> {
    let mut list = recent(dir);
    list.retain(|p| p != path);
    list.insert(0, path.to_path_buf());
    list.truncate(MAX_RECENT);
    save_recent(dir, &list);
    list
}

/// Takes `path` off the recent setups of `dir` (a file that cannot be opened any more); -> the list.
pub fn forget(dir: &Path, path: &Path) -> Vec<PathBuf> {
    let mut list = recent(dir);
    list.retain(|p| p != path);
    save_recent(dir, &list);
    list
}

/// The setup's name in a file name: `exp.verse-setup.json` (in any case) -> `exp`; another name as it is.
pub fn setup_stem(file_name: &str) -> &str {
    // (both extensions have the same length)
    file_name
        .len()
        .checked_sub(SETUP_EXTENSION.len())
        .and_then(|cut| {
            let ext = file_name.get(cut..)?;
            (ext.eq_ignore_ascii_case(SETUP_EXTENSION)
                || ext.eq_ignore_ascii_case(PROSE_SETUP_EXTENSION))
            .then(|| &file_name[..cut])
        })
        .unwrap_or(file_name)
}

/// Empties the recent setups of `dir`.
pub fn forget_all(dir: &Path) {
    save_recent(dir, &[]);
}

fn save_recent(dir: &Path, list: &[PathBuf]) {
    let names: Vec<String> = list
        .iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    if std::fs::create_dir_all(dir).is_ok() {
        let _ = std::fs::write(
            dir.join(RECENT_FILE),
            serde_json::to_vec(&names).unwrap_or_default(),
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("verse-setup-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn the_extension_is_checked_and_added() {
        assert!(is_setup_name(Path::new("/a/run.verse-setup.json")));
        assert!(is_setup_name(Path::new("/a/RUN.VERSE-SETUP.JSON")));
        assert!(!is_setup_name(Path::new("/a/run.json")));
        assert!(!is_setup_name(Path::new("/a/run.verse")));
        assert_eq!(
            with_setup_extension(Path::new("/a/run")),
            PathBuf::from("/a/run.verse-setup.json")
        );
        assert_eq!(
            with_setup_extension(Path::new("/a/run.json")),
            PathBuf::from("/a/run.verse-setup.json")
        );
        assert_eq!(
            with_setup_extension(Path::new("/a/run.verse-setup.json")),
            PathBuf::from("/a/run.verse-setup.json")
        );
    }

    /// A setup file of the ProSE app is read, and never written: a save goes to one of this app.
    #[test]
    fn a_setup_of_the_prose_app_is_one_too() {
        let dir = scratch("prose");
        let old = dir.join("exp.prose-setup.json");
        std::fs::write(&old, "{\"format\":\"prose-setup\"}").unwrap();
        assert_eq!(read_setup(&old).unwrap(), "{\"format\":\"prose-setup\"}");
        assert_eq!(setup_stem("Exp.PROSE-SETUP.json"), "Exp");
        assert!(is_prose_setup(Path::new("/a/Exp.PROSE-SETUP.json")));
        assert!(!is_prose_setup(Path::new("/a/exp.verse-setup.json")));
        assert_eq!(
            write_setup(&old, "{\"format\":\"verse-setup\"}").unwrap(),
            dir.join("exp.verse-setup.json")
        );
        assert_eq!(read_setup(&old).unwrap(), "{\"format\":\"prose-setup\"}");
        assert_eq!(remember(&dir, &old), vec![old]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_setup_is_written_and_read_back() {
        let dir = scratch("roundtrip");
        let written = write_setup(&dir.join("exp"), "{\"format\":\"verse-setup\"}").unwrap();
        assert_eq!(written, dir.join("exp.verse-setup.json"));
        assert_eq!(
            read_setup(&written).unwrap(),
            "{\"format\":\"verse-setup\"}"
        );
        // (no partial file is left)
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn other_files_and_large_ones_are_refused() {
        let dir = scratch("refused");
        let other = dir.join("data.json");
        std::fs::write(&other, "{}").unwrap();
        assert!(read_setup(&other)
            .unwrap_err()
            .contains("not a VerSE setup file"));
        assert!(read_setup(&dir.join("gone.verse-setup.json"))
            .unwrap_err()
            .contains("cannot be read"));
        let large = dir.join("large.verse-setup.json");
        std::fs::write(&large, vec![b' '; MAX_SETUP_BYTES as usize + 1]).unwrap();
        assert!(read_setup(&large).unwrap_err().contains("too large"));
        let folder = dir.join("folder.verse-setup.json");
        std::fs::create_dir_all(&folder).unwrap();
        assert!(read_setup(&folder).unwrap_err().contains("not a file"));
        let binary = dir.join("binary.verse-setup.json");
        std::fs::write(&binary, [0xff, 0xfe, 0x00]).unwrap();
        assert!(read_setup(&binary).unwrap_err().contains("not a text file"));
        let too_much = " ".repeat(MAX_SETUP_BYTES as usize + 1);
        assert!(write_setup(&dir.join("big"), &too_much)
            .unwrap_err()
            .contains("too large"));
        assert!(!dir.join("big.verse-setup.json").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn recent_setups_are_kept_latest_first_once_each() {
        let dir = scratch("recent");
        assert!(recent(&dir).is_empty());
        let a = dir.join("a.verse-setup.json");
        let b = dir.join("b.verse-setup.json");
        remember(&dir, &a);
        remember(&dir, &b);
        assert_eq!(remember(&dir, &a), vec![a.clone(), b.clone()]);
        for k in 0..20 {
            remember(&dir, &dir.join(format!("p{k}.verse-setup.json")));
        }
        assert_eq!(recent(&dir).len(), MAX_RECENT);
        assert_eq!(recent(&dir)[0], dir.join("p19.verse-setup.json"));
        // a broken list is no list; entries that are no setup files are left out
        std::fs::write(dir.join(RECENT_FILE), "not json").unwrap();
        assert!(recent(&dir).is_empty());
        std::fs::write(
            dir.join(RECENT_FILE),
            "[\"relative.verse-setup.json\", \"/x/y.txt\"]",
        )
        .unwrap();
        assert!(recent(&dir).is_empty());
        forget_all(&dir);
        assert!(recent(&dir).is_empty());
        // one entry taken off (its file is gone), the others kept in their order
        let c = dir.join("c.verse-setup.json");
        remember(&dir, &a);
        remember(&dir, &b);
        remember(&dir, &c);
        assert_eq!(forget(&dir, &b), vec![c.clone(), a.clone()]);
        assert_eq!(recent(&dir), vec![c, a]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_setups_name_is_its_file_name_without_the_extension_in_any_case() {
        assert_eq!(setup_stem("exp.verse-setup.json"), "exp");
        assert_eq!(setup_stem("Exp.VERSE-SETUP.JSON"), "Exp");
        assert_eq!(setup_stem("Ölmühle.verse-setup.json"), "Ölmühle");
        assert_eq!(setup_stem("exp.json"), "exp.json");
        assert_eq!(setup_stem("json"), "json");
        // (a multi-byte character where the extension would start: no panic)
        assert_eq!(setup_stem("ééééééééé"), "ééééééééé");
    }
}
