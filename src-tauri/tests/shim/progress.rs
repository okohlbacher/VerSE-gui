//! VerSE's log lines (fixtures of real runs) as progress events.

use super::*;
use verse_desktop_lib::progress::ProgressTracker;

type Step = (String, i32, f64);

fn steps_of(fixture_name: &str, names: &[&str]) -> Vec<Step> {
    let mut tracker = ProgressTracker::new(names.iter().map(|n| n.to_string()).collect());
    let mut steps = Vec::new();
    for line in fixture(fixture_name).lines() {
        if let Some(p) = tracker.feed(line) {
            steps.push((p.label, p.file, p.fraction));
        }
    }
    steps
}

#[test]
fn a_log_of_prose_gives_the_same_progress() {
    // (the lines are the same but for the tag; "prose-closed-two-files-peptdeep" below is one as ProSE wrote it)
    for name in [
        "verse-chunked-two-files-peptdeep.stdout.txt",
        "verse-gpu-parts-calibrated-three-files.stdout.txt",
    ] {
        let progress = |text: &str| {
            let mut tracker = ProgressTracker::new(Vec::new());
            text.lines()
                .filter_map(|line| tracker.feed(line))
                .map(|p| (p.label, p.file, p.fraction, p.device))
                .collect::<Vec<_>>()
        };
        let log = fixture(name);
        assert!(log.contains("[VerSE] "), "{name}");
        let steps = progress(&log);
        assert!(steps.len() > 5, "{name}");
        assert_eq!(
            progress(&log.replace("[VerSE] ", "[ProSE] ")),
            steps,
            "{name}"
        );
    }
}

fn labels(steps: &[Step]) -> Vec<&str> {
    steps.iter().map(|s| s.0.as_str()).collect()
}

fn assert_monotone(steps: &[Step]) {
    for pair in steps.windows(2) {
        assert!(pair[1].2 >= pair[0].2, "the fraction goes back: {pair:?}");
    }
    assert!(
        steps.iter().all(|s| (0.0..=1.0).contains(&s.2)),
        "{steps:?}"
    );
}

#[test]
fn progress_lines_become_events_with_file_and_fraction() {
    // real output of ProSE (the lines' tag is "[ProSE]"): two files, PeptDeep and Percolator on, closed search
    let steps = steps_of(
        "prose-closed-two-files-peptdeep.stdout.txt",
        &["DatabaseSuitability_1.mzML", "DatabaseSuitability_2.mzML"],
    );
    assert_eq!(
        labels(&steps),
        [
            "Searching DatabaseSuitability_1.mzML (1 of 2)...",
            "Building the fragment index...",
            "Searching DatabaseSuitability_1.mzML (1 of 2)...",
            "Adding PeptDeep rescoring features...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Searching DatabaseSuitability_2.mzML (2 of 2)...",
            "Adding PeptDeep rescoring features...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            // (without -qpx_extended: the views' lines are not there)
            "Preparing the spectrum view (file 1 of 2)...",
            "Pooling the files...",
            "Writing the results...",
        ]
    );
    let files: Vec<i32> = steps.iter().map(|s| s.1).collect();
    assert_eq!(files, [0, 0, 0, 0, 0, 0, 1, 1, 1, 1, -1, -1, -1]);
    assert_eq!(steps[0].2, 0.0, "the first file starts at 0");
    // the second file's step starts where the first one's share ends: half of the 35 % for the files' search
    assert!((steps[6].2 - 0.175).abs() < 1e-9, "{:?}", steps[6]);
    // the spectrum views follow the files' search, not 95 %
    assert!((steps[10].2 - 0.35).abs() < 1e-9, "{:?}", steps[10]);
    assert!(
        (steps[11].2 - 0.95).abs() < 1e-9,
        "pooling holds at 95 %: {:?}",
        steps[11]
    );
    assert_monotone(&steps);
}

#[test]
fn progress_names_the_file_by_the_original_name_not_the_symlink() {
    // the fixture names the files "1__DatabaseSuitability_1.mzML" (the shim's link); the label shows the user's name
    let steps = steps_of(
        "prose-closed-two-files-peptdeep.stdout.txt",
        &["First run.mzML", "Zweite Probe ä.mzML.gz"],
    );
    assert_eq!(steps[0].0, "Searching First run.mzML (1 of 2)...");
    assert!(labels(&steps).contains(&"Searching Zweite Probe ä.mzML.gz (2 of 2)..."));
    // without names, the line's own file name is used
    let plain = steps_of("prose-closed-two-files-peptdeep.stdout.txt", &[]);
    assert_eq!(
        plain[0].0,
        "Searching 1__DatabaseSuitability_1.mzML (1 of 2)..."
    );
}

#[test]
fn progress_of_a_single_open_search_ends_with_the_modification_analysis() {
    let steps = steps_of(
        "verse-open-one-file.stdout.txt",
        &["DatabaseSuitability_1.mzML"],
    );
    assert_eq!(
        labels(&steps),
        [
            "Searching DatabaseSuitability_1.mzML (1 of 1)...",
            "Building the fragment index...",
            "Searching DatabaseSuitability_1.mzML (1 of 1)...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Analysing modifications...",
            "Writing the results...",
        ]
    );
    assert_eq!(steps.last().unwrap().1, -1);
    assert_monotone(&steps);
}

#[test]
fn progress_of_several_open_files_pools_after_the_last_modification_analysis() {
    let steps = steps_of("verse-open-two-files.stdout.txt", &["a.mzML", "b.mzML"]);
    let l = labels(&steps);
    assert_eq!(
        &l[l.len() - 4..],
        [
            "Analysing modifications...",
            "Preparing the spectrum view (file 1 of 2)...",
            "Pooling the files...",
            "Writing the results..."
        ]
    );
    assert_eq!(
        l.iter()
            .filter(|x| **x == "Analysing modifications...")
            .count(),
        2
    );
    assert_eq!(
        steps
            .iter()
            .find(|s| s.0 == "Pooling the files...")
            .unwrap()
            .1,
        -1
    );
    assert_monotone(&steps);
}

const CHUNK_NAMES: [&str; 2] = ["a.mzML", "b.mzML"];

fn chunk_labels(n: usize) -> Vec<String> {
    (1..=n)
        .map(|k| format!("Searching database chunk {k} of {n}..."))
        .collect()
}

#[test]
fn a_chunked_search_of_two_files_reports_its_chunks_and_each_files_rescoring() {
    // real output: `database:chunk_size 20` on two inputs prints no "Searching" line (chunk-major mode)
    let steps = steps_of("verse-chunked-two-files-peptdeep.stdout.txt", &CHUNK_NAMES);
    let mut expected = vec!["Reading the spectra...".to_string()];
    expected.extend(chunk_labels(17));
    expected.extend(
        [
            "Adding PeptDeep rescoring features...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Adding PeptDeep rescoring features...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            // (no end marker of the last file in a closed chunked search, and this VerSE had no -qpx_extended)
            "Pooling the files...",
            "Writing the results...",
        ]
        .map(String::from),
    );
    assert_eq!(
        labels(&steps),
        expected.iter().map(String::as_str).collect::<Vec<_>>()
    );
    let files: Vec<i32> = steps.iter().map(|s| s.1).collect();
    assert!(
        files[..18].iter().all(|f| *f == -1),
        "reading and chunks are outside the files"
    );
    assert_eq!(files[18..], [0, 0, 0, 1, 1, 1, -1, -1]);
    // the chunks take the first half of the files' 35 % of the bar, in 17 equal steps
    assert_eq!(steps[1].2, 0.0);
    assert!(
        (steps[17].2 - 16.0 / 17.0 * 0.5 * 0.35).abs() < 1e-9,
        "{:?}",
        steps[17]
    );
    // the files' rescoring follows, file 1 after file 0
    assert!(
        steps[18].2 >= 0.175 && steps[23].2 > steps[20].2 && steps[23].2 < 0.35,
        "{steps:?}"
    );
    assert!((steps[24].2 - 0.95).abs() < 1e-9 && (steps[25].2 - 0.97).abs() < 1e-9);
    assert_monotone(&steps);
}

#[test]
fn a_chunked_search_of_one_file_reports_its_chunks() {
    let steps = steps_of(
        "verse-chunked-one-file-peptdeep.stdout.txt",
        &CHUNK_NAMES[..1],
    );
    let mut expected = vec!["Reading the spectra...".to_string()];
    expected.extend(chunk_labels(17));
    expected.extend(
        [
            "Adding PeptDeep rescoring features...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Writing the results...",
        ]
        .map(String::from),
    );
    assert_eq!(
        labels(&steps),
        expected.iter().map(String::as_str).collect::<Vec<_>>()
    );
    assert_eq!(
        steps[18..21].iter().map(|s| s.1).collect::<Vec<_>>(),
        [0, 0, 0]
    );
    assert_eq!(steps.last().unwrap().1, -1);
    assert_monotone(&steps);
}

#[test]
fn a_chunked_open_search_pools_after_the_aggregate_modification_analysis() {
    // no PeptDeep: the mapping line starts each file's rescoring
    let steps = steps_of("verse-chunked-open-two-files.stdout.txt", &CHUNK_NAMES);
    let l = labels(&steps);
    assert_eq!(l[0], "Reading the spectra...");
    assert_eq!(l[1], "Searching database chunk 1 of 4...");
    assert_eq!(
        l[5..],
        [
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Mapping peptides to proteins...",
            "Rescoring with Percolator...",
            "Preparing the spectrum view (file 1 of 2)...",
            "Pooling the files...",
            "Writing the results...",
        ]
    );
    assert_eq!(
        steps[5..12].iter().map(|s| s.1).collect::<Vec<_>>(),
        [0, 0, 1, 1, -1, -1, -1]
    );
    assert_monotone(&steps);
}

#[test]
fn progress_never_stalls_on_lines_it_does_not_know() {
    // unknown lines between the known ones change nothing, in every mode
    for (fixture, names) in [
        (
            "prose-closed-two-files-peptdeep.stdout.txt",
            &CHUNK_NAMES[..],
        ),
        (
            "verse-chunked-two-files-peptdeep.stdout.txt",
            &CHUNK_NAMES[..],
        ),
        (
            "verse-chunked-one-file-peptdeep.stdout.txt",
            &CHUNK_NAMES[..1],
        ),
        ("verse-open-one-file.stdout.txt", &CHUNK_NAMES[..1]),
    ] {
        let plain = steps_of(fixture, names);
        let mut tracker = ProgressTracker::new(names.iter().map(|n| n.to_string()).collect());
        let mut noisy = Vec::new();
        for line in fixture_lines(fixture) {
            for junk in [
                "",
                "[VerSE] something new",
                "Chunk",
                "Chunk x/y",
                "[VerSE] Chunk-major",
                "Mapping",
                "[PeptDeepRescoring",
            ] {
                assert!(tracker.feed(junk).is_none(), "{junk:?} in {fixture}");
            }
            if let Some(p) = tracker.feed(&line) {
                noisy.push((p.label, p.file, p.fraction));
            }
        }
        assert_eq!(noisy, plain, "{fixture}");
    }
}

fn fixture_lines(name: &str) -> Vec<String> {
    fixture(name).lines().map(String::from).collect()
}

#[test]
fn a_chunked_search_pools_on_the_protein_inference_line_of_current_verse() {
    // Since OpenMS #10707 the pooled protein inference and FDR logs "[VerSE] Protein inference on …" (the recorded runs
    // have the earlier "[VerSE] Merged protein inference + FDR …"): the same steps
    let fixture_name = "verse-chunked-two-files-peptdeep.stdout.txt";
    let mut tracker = ProgressTracker::new(CHUNK_NAMES.iter().map(|n| n.to_string()).collect());
    let mut steps = Vec::new();
    let mut replaced = 0;
    for line in fixture_lines(fixture_name) {
        let line = if line.starts_with("[VerSE] Merged protein inference") {
            replaced += 1;
            "[VerSE] Protein inference on 1792 PSMs (2 of them up to FDR:protein_inference_PSM, not reported), protein \
             score PEP: 51 target and 3 decoy proteins."
                .to_string()
        } else {
            line
        };
        if let Some(p) = tracker.feed(&line) {
            steps.push((p.label, p.file, p.fraction));
        }
    }
    assert_eq!(replaced, 1);
    assert_eq!(steps, steps_of(fixture_name, &CHUNK_NAMES));
    assert!(labels(&steps).contains(&"Pooling the files..."));
}

#[test]
fn progress_reports_the_calibration_pass() {
    let steps = steps_of(
        "verse-calibration-one-file.stdout.txt",
        &["DatabaseSuitability_1.mzML"],
    );
    assert!(
        labels(&steps).contains(&"Running calibration pass..."),
        "{:?}",
        labels(&steps)
    );
    assert!(
        !labels(&steps).contains(&"Rescoring with Percolator..."),
        "rescoring was off in this run"
    );
    assert_monotone(&steps);
}

#[test]
fn lines_without_a_step_give_no_event() {
    let mut tracker = ProgressTracker::new(vec!["a.mzML".into()]);
    for line in [
        "",
        "Generating fragments...",
        "Collapsed 12 repeated peptidoform occurrences.",
        "random text",
        "[VerSE] open_search=false (precursor tolerance [-10, +10] ppm)",
    ] {
        assert!(tracker.feed(line).is_none(), "{line:?}");
    }
}

/// The steps with where the search runs, of a fixture of the example as three inputs.
fn device_steps(fixture_name: &str) -> Vec<(String, i32, f64, Option<&'static str>)> {
    let names = ["run1.mzML", "run2.mzML", "run3.mzML"].map(String::from);
    let mut tracker = ProgressTracker::new(names.to_vec());
    fixture(fixture_name)
        .lines()
        .filter_map(|line| tracker.feed(line))
        .map(|p| (p.label, p.file, p.fraction, p.device))
        .collect()
}

#[test]
fn a_gpu_search_says_so_and_its_index_is_no_files() {
    // real output of VerSE with Metal (Percolator's lines left out), `-Search:gpu always`: the second file starts before
    // the index is built, and the GPU's index has no "Fragment index built!"
    let steps = device_steps("verse-gpu-three-files.stdout.txt");
    let index = steps
        .iter()
        .position(|s| s.0 == "Building the fragment index...")
        .unwrap();
    assert_eq!(steps[index].1, -1);
    assert_eq!(steps[index].3, None, "VerSE has not planned yet");
    // the plan ends the index
    assert!(steps[index + 1].0.starts_with("Searching run"), "{steps:?}");
    assert!(
        steps[index + 1..].iter().all(|s| s.3 == Some("gpu")),
        "{steps:?}"
    );
    assert!(steps.windows(2).all(|p| p[1].2 >= p[0].2), "{steps:?}");
    assert_eq!(steps.last().unwrap().0, "Writing the results...");
}

#[test]
fn auto_keeps_a_small_search_on_the_cpu() {
    let steps = device_steps("verse-gpu-auto-cpu-three-files.stdout.txt");
    assert_eq!(steps.last().unwrap().3, Some("cpu"));
    assert!(steps.iter().all(|s| s.3 != Some("gpu")), "{steps:?}");
}

#[test]
fn an_open_search_is_on_the_gpu_once_it_has_searched_there() {
    // its plan leaves it open ("on the GPU, if its free memory holds the index")
    let steps = device_steps("verse-gpu-open-three-files.stdout.txt");
    assert_eq!(steps.last().unwrap().3, Some("gpu"));
    assert!(steps.iter().all(|s| s.3 != Some("cpu")), "{steps:?}");
}

const GPU_PLAN: &str = "[VerSE] Plan: the whole database (5 peptides, an index of about 0.1 GiB on the host) is searched on the GPU (CUDA device 0). It builds no fragment index.";
const ON_GPU: &str = "[VerSE] Candidates of 100 of 139 spectra searched on the GPU in 0.002384 s, those of 0 scored there";
const GPU_LOST: &str = "[FragmentIndex] GPU device 0 failed, searching on the CPU from here on.";

#[test]
fn a_gpu_that_fails_is_reported_as_the_cpu() {
    // (VerSE's warnings, which it writes to stderr)
    for lost in [
        GPU_LOST,
        "[FragmentIndex] GPU search failed on 3 batches in a row, continuing on the CPU.",
        "[FragmentIndex] GPU search not available, searching on the CPU: out of memory",
        "[FragmentIndex] GPU search not available, indexing the fragments on the CPU: out of memory",
        "[FragmentIndex] The memory does not hold the fragment index: searching on the CPU without one, which is slow (avoid it with 'gpu' = 'off').",
    ] {
        let mut tracker = ProgressTracker::new(vec!["a.mzML".into()]);
        tracker.feed("[VerSE] [1/1] Searching /s/1__a.mzML");
        let planned = tracker.feed(GPU_PLAN).unwrap();
        assert_eq!(planned.device, Some("gpu"));
        // a batch the CPU or another device takes over is not the end of the GPU
        for line in [
            "[FragmentIndex] GPU search of the spectra 0 to 9 failed, searching them on the CPU: out of memory",
            "[FragmentIndex] GPU search of the spectra 0 to 9 failed, searching its spectra on the CPU: out of memory",
            "[FragmentIndex] GPU device 1 failed, searching on the others from here on.",
        ] {
            assert!(tracker.feed_stderr(line).is_none(), "{line}");
        }
        let p = tracker.feed_stderr(lost).expect(lost);
        assert_eq!(p.device, Some("cpu"), "{lost}");
        assert_eq!(
            (p.label, p.file, p.fraction),
            (planned.label, 0, planned.fraction)
        );
        // the spectra the GPU had done before are still reported, after its loss
        assert!(tracker.feed(ON_GPU).is_none(), "{lost}");
        let p = tracker
            .feed("[VerSE] Rescoring the PSMs with Percolator...")
            .unwrap();
        assert_eq!(p.device, Some("cpu"), "{lost}");
        // the next plan counts again
        let p = tracker.feed(GPU_PLAN).unwrap();
        assert_eq!(p.device, Some("gpu"), "{lost}");
    }
}

#[test]
fn the_next_part_of_the_database_tries_the_gpu_again() {
    // (VerSE logs the plan of the first part only)
    let mut tracker = ProgressTracker::new(vec!["a.mzML".into()]);
    tracker.feed("[VerSE] Part 1/3 of the database");
    tracker.feed(GPU_PLAN);
    assert_eq!(tracker.feed_stderr(GPU_LOST).unwrap().device, Some("cpu"));
    assert!(tracker.feed(ON_GPU).is_none());
    let p = tracker.feed("[VerSE] Part 2/3 of the database").unwrap();
    assert_eq!(p.device, Some("cpu"));
    assert_eq!(tracker.feed(ON_GPU).unwrap().device, Some("gpu"));
}

#[test]
fn the_parts_of_a_database_take_the_chunks_share_then_the_files_follow() {
    // real output of VerSE with Metal: `database:chunk_size` 1000, 9 parts, three files searched after them
    let steps = device_steps("verse-gpu-parts-three-files.stdout.txt");
    let l: Vec<&str> = steps.iter().map(|s| s.0.as_str()).collect();
    for k in 1..=9 {
        let label = format!("Searching database chunk {k} of 9...");
        let step = steps.iter().find(|s| s.0 == label).expect(&label);
        assert_eq!(step.1, -1);
        assert!(
            (step.2 - (k - 1) as f64 / 9.0 * 0.175).abs() < 1e-9,
            "{step:?}"
        );
    }
    assert!(!l.contains(&"Building the fragment index..."), "{l:?}");
    let last_part = l
        .iter()
        .rposition(|l| l.starts_with("Searching database chunk"))
        .unwrap();
    let first_file = l
        .iter()
        .position(|l| l.starts_with("Searching run1"))
        .unwrap();
    assert!(first_file > last_part);
    assert!(steps[first_file].2 >= 0.175 - 1e-9, "{steps:?}");
    assert!(steps.windows(2).all(|p| p[1].2 >= p[0].2), "{steps:?}");
    assert_eq!(steps.last().unwrap().3, Some("gpu"));
}

#[test]
fn the_calibration_goes_through_the_parts_first() {
    // real output of VerSE with Metal: `database:chunk_size` 2500, 4 parts, calibration on (the default): parts 4 to 2 for
    // the calibration, then 1 to 4; the third file is read after the first index is built
    let steps = device_steps("verse-gpu-parts-calibrated-three-files.stdout.txt");
    let mut l: Vec<&str> = steps.iter().map(|s| s.0.as_str()).collect();
    l.dedup();
    assert_eq!(
        l[..9],
        [
            "Reading the spectra...",
            "Calibrating on database chunk 4 of 4...",
            "Calibrating on database chunk 3 of 4...",
            "Calibrating on database chunk 2 of 4...",
            "Searching database chunk 1 of 4...",
            "Searching database chunk 2 of 4...",
            "Searching database chunk 3 of 4...",
            "Searching database chunk 4 of 4...",
            "Searching run1.mzML (1 of 3)...",
        ]
    );
    // the seven passes share the chunks' part of the bar
    let mut passes: Vec<f64> = steps
        .iter()
        .filter(|s| s.0.contains(" database chunk "))
        .map(|s| s.2)
        .collect();
    passes.dedup();
    assert_eq!(passes.len(), 7, "{steps:?}");
    for (pass, at) in passes.iter().enumerate() {
        assert!((at - pass as f64 / 7.0 * 0.175).abs() < 1e-9, "{passes:?}");
    }
    assert!(steps.windows(2).all(|p| p[1].2 >= p[0].2), "{steps:?}");
}

#[test]
fn a_later_group_of_files_goes_through_the_parts_again() {
    // the memory does not hold the spectra of both files: the last part is still indexed for the second one, whose
    // calibration begins with the part before it
    let mut tracker = ProgressTracker::new(vec!["a.mzML".into(), "b.mzML".into()]);
    let steps: Vec<Step> = [
        "[VerSE] Loading /s/1__a.mzML",
        "[VerSE] Part 3/3 of the database",
        "[VerSE] Part 2/3 of the database",
        "[VerSE] Part 1/3 of the database",
        "[VerSE] Part 2/3 of the database",
        "[VerSE] Part 3/3 of the database",
        "[VerSE] [1/2] Searching /s/1__a.mzML",
        "[VerSE] Loading /s/2__b.mzML",
        "[VerSE] Part 2/3 of the database",
        "[VerSE] Part 1/3 of the database",
        "[VerSE] Part 2/3 of the database",
        "[VerSE] Part 3/3 of the database",
        "[VerSE] [2/2] Searching /s/2__b.mzML",
    ]
    .iter()
    .filter_map(|line| tracker.feed(line))
    .map(|p| (p.label, p.file, p.fraction))
    .collect();
    assert_eq!(
        labels(&steps),
        [
            "Reading the spectra...",
            "Calibrating on database chunk 3 of 3...",
            "Calibrating on database chunk 2 of 3...",
            "Searching database chunk 1 of 3...",
            "Searching database chunk 2 of 3...",
            "Searching database chunk 3 of 3...",
            "Searching a.mzML (1 of 2)...",
            "Calibrating on database chunk 2 of 3...",
            "Searching database chunk 1 of 3...",
            "Searching database chunk 2 of 3...",
            "Searching database chunk 3 of 3...",
            "Searching b.mzML (2 of 2)...",
        ]
    );
    assert_monotone(&steps);
    // a part that is none
    for line in [
        "[VerSE] Part 0/3 of the database",
        "[VerSE] Part 4/3 of the database",
        "[VerSE] Part 0/0 of the database",
    ] {
        assert!(tracker.feed(line).is_none(), "{line}");
    }
}

#[test]
fn a_search_that_starts_again_counts_its_files_again() {
    let mut tracker = ProgressTracker::new(vec!["a.mzML".into(), "b.mzML".into()]);
    let overlap = "[VerSE] The post-processing of a file runs next to the search of the next one, with 9 threads";
    let mapping =
        "[VerSE] Protein mapping from one pass over the database: 206 sequences, 201 proteins.";
    let done = "[VerSE] Closed search mode - per-file modification analysis skipped";
    // the GPU is lost while file 2 is searched, after file 1 was mapped
    for line in [
        overlap,
        "[VerSE] [1/2] Searching /s/1__a.mzML",
        GPU_PLAN,
        "[VerSE] [2/2] Searching /s/2__b.mzML",
        mapping,
        done,
    ] {
        tracker.feed(line);
    }
    let lost = tracker.feed_stderr(GPU_LOST).unwrap();
    assert!(tracker
        .feed("[VerSE] The GPU was given up, and the memory does not hold the fragment index on the CPU: the parts of the database are decided again, for the CPU. The search starts again.")
        .is_none());
    // the parts, and the files from the first one on
    assert!(tracker.feed(overlap).is_none());
    let p = tracker.feed("[VerSE] Loading /s/1__a.mzML").unwrap();
    assert_eq!((p.label.as_str(), p.file), ("Reading the spectra...", -1));
    assert_eq!(p.fraction, lost.fraction, "the bar does not go back");
    assert_eq!(p.device, Some("cpu"));
    for line in [
        "[VerSE] Part 1/2 of the database",
        "[VerSE] Part 2/2 of the database",
        "[VerSE] [1/2] Searching /s/1__a.mzML",
        "[VerSE] [2/2] Searching /s/2__b.mzML",
    ] {
        assert!(tracker.feed(line).is_some(), "{line}");
    }
    // file 1 is mapped and done while file 2 is searched: no step of file 2, and not the end of the search
    assert!(tracker.feed(mapping).is_none());
    assert!(tracker.feed(done).is_none());
    let p = tracker.feed(mapping).unwrap();
    assert_eq!(
        (p.label.as_str(), p.file),
        ("Mapping peptides to proteins...", 1)
    );
    let p = tracker.feed(done).unwrap();
    assert_eq!(p.label, "Preparing the spectrum view (file 1 of 2)...");
}
