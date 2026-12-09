# Autonomous milestone checkpoints

Base `121bdfb`, branch `feat/phase2-autonomous`. Local commits only.

## M1 · 2d3cafc · passed

The fast-forward pull reported up to date. `tools/build.sh` deferred with exit 75 (3.3 GiB available, 8 GiB required). `.tools/phase2/build-cycle M1` used Switchyard compute run on Chungus2, disposable scratch, the portable toolchain and guarded `tools/build.sh` with four workers. Remote CTest passed seven suites in 0.34 s and skipped the display test. Scratch was removed and the lease released. A quoting error while drafting this log repeated the verification. Switchyard confirmed release again and Git still showed the milestone commit at HEAD.

`.tools/phase2/local-gates multi_window` ran all seven Phase 1 suites and the new GPU test on steam-machine1. Seeded hydration took 0.562 ms. Both Wayland and X11 presented three frames on each of two windows with one device initialization. The next process restored both windows, closed the secondary and presented through frame seven on the primary. The third process restored just the primary. Ctrl+Shift+N opens another workspace view.


## M2 · f7bd436 · passed

`.tools/phase2/build-cycle M2` passed seven headless suites, with two GPU suites deferred to the workstation (0.35 s remote CTest). `.tools/phase2/local-gates multi_window pane_modules` passed on both display drivers. Seeded hydration was 0.760 ms. Five presented frames exercised the SDF primitives, a click selecting the second real PTY, a syntax-broken pane beside a working timeline, and successful reload with both state-table identities intact. Switchyard reported free after scratch cleanup.

## M3 · cd765f5 · passed

`.tools/phase2/build-cycle M3` built with system shaderc and a cached, pinned Ghostty library from the previous guarded build. Remote CTest passed seven headless tests (three display tests skipped) in 0.37 s. `.tools/phase2/local-gates multi_window pane_modules shader_effects` passed on steam-machine1. Both display drivers presented five CRT-enabled frames. Wayland readback changed from BGRA `bb4488ff` to `93356bff` with CRT. A probe of source texture, float uniform and cursor produced `bbaf4cff`, unchanged through a GLSL syntax error. Red then decayed 76 → 38 → 19 → 9 → 4 with history enabled. X11 showed the same decay. Both static windows used zero CPU ticks in 0.5 s. Switchyard confirmed release.
