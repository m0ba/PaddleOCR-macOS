# Changelog

All notable changes to PaddleOCR for macOS are documented here. The release
workflow extracts the section matching the `VERSION` file and uses it as the
GitHub Release body.

## [Unreleased]

- No unreleased changes yet.

## [1.5.3] - 2026-12-21

### Fixed

- Fixed the Xiaomi MiCamera (皓のMIUI) first-frame race: the camera preview now
  pulls the cached frame immediately when the SwiftUI preview binds, and the
  book-scan viewfinder is created as soon as authorization completes instead of
  waiting for `hasFrame`.
- Merged the book-scan camera frame and four-corner overlay into one custom
  NSView using centered source cropping, avoiding black previews from the
  Xiaomi camera extension.
- Added a clear waiting state and 4.5-second no-frame watchdog message instead
  of a silent black viewfinder.

### Verified

- Real Xiaomi rear camera: 1280×720 frames, raw-frame mean ≈ (95, 94, 88),
  standard deviation ≈ 55; whole-book viewfinder mean ≈ (94, 95, 91),
  standard deviation ≈ 51, near-black pixels ≈ 1.7%.

## [1.5.2] - 2026-12-20

### Changed

- Made the book-scan left and right panes equal width (50:50).
- Camera windows now show an “开启摄像头 / 启用摄像头” placeholder first on
  every open; the camera is only started after the user clicks the button. The
  explanatory small print was removed.
- “完成整书” now stops the camera and keeps the book-scan window open while
  remaining pages finish in the background.

## [1.5.1] - 2026-12-20

### Added

- Added Markdown editing for single-document results, whole-book documents and
  individual scanned pages.
- Saving edits updates the preview, `result.md`, `book.md`, session metadata
  and the self-contained HTML export.
- Moved “导出” to the far right of the result action bar.

## [1.5.0] - 2026-12-20

### Added

- First release of whole-book scanning: fixed-region four-corner perspective
  correction, manual page capture, serial OCR queue, crash-safe queue images,
  history, per-page replace/insert, and whole-book export.
- Added the compact 1040×780 book-scan window with tall centered-fill
  viewfinder and a dedicated history button in the book-scan card.

## [1.4.1] - 2026-12-20

### Fixed

- Restored Xiaomi MiCamera rendering by drawing captured sample-buffer frames
  directly in a custom preview canvas instead of relying on
  `AVCaptureVideoPreviewLayer`.

## [1.4.0] - 2026-12-20

### Changed

- Reduced the main window to 358×670 and widened the floating result panel to
  645×600.
- Added Word and PDF export with Songti SC + Times New Roman mixed typesetting.

## [1.3.0] - 2026-12-20

### Changed

- Refactored the app into three focused pages: Workspace, Models and Settings.
- Made model download source, model plans and storage management explicit.

## [1.2.0] - 2026-12-20

### Added

- Local model profiles (8-bit / 4-bit, VL 1.8 / 1.6), camera capture with crop
  selection, and result history/export workflows.

## [1.0.0] - 2026-12-20

### Added

- Initial local Apple Silicon PaddleOCR-VL macOS application with bundled
  Python/MLX runtimes and a native SwiftUI interface.
