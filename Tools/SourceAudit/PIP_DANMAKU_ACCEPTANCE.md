# Native PiP danmaku visual acceptance

This external macOS-only verifier is test tooling, never part of the player App.
The system panel belongs to PIPAgent, so visual inspection runs separately from
the player; the implementation needs no screen recording or new media permissions.

Build `Tools/SourceAudit/pip-danmaku-visual.swift` with `xcrun swiftc -O`. Run the binary with an owner-only
evidence directory outside the repository and packaging roots. Set
`OKVIDEO_PLAYER_UI_VISUAL_OUTPUT` to that same directory in the test host, and
`OKVIDEO_PIP_FIXTURE` to a locally generated synthetic H.264 clip at least 60 seconds
long. Its background must be purple with a moving green block, matching the
existing `PictureInPictureIINAStage0/Source/fixture.swift` generator. Generate 1,800
frames at 30 fps for the longer fixture. Tests add independent cyan danmaku.
The desktop and the external verifier's existing capture capability must be
available; do not add capture permissions to the player App.

Run `PictureInPictureDanmakuPrototypeTests`, then
`PictureInPictureDanmakuGeometryTests` and `PictureInPictureDanmakuNativeTests`
in an isolated Release test host. The prototype deliberately uses a test-only
frame driver to assess native composition before integrating visibility policy.
The integration test uses the production coordinator, retained SwiftUI overlay,
and original display driver. It checks video/overlay identity, pause, speed,
seek, main-window hiding, return, and player replacement. Geometry tests cover
resize, restore order, and pause/buffer/seek/detach scheduling.

At each checkpoint the test writes `request.json`. The verifier samples only
system PiP windows, confirms the synthetic video and independent overlay colors,
and writes a PNG and JSON receipt. The test waits for that receipt, so merely
opening a controller does not satisfy the visible-composition gate. Inspect
retained images as well. Stop the verifier after the test run; it also exits
after ten minutes. Keep evidence outside source archives.
