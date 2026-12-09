# Interface feedback

`ui-feedback.wav` is an original synthesized sound for Oriel, included under
the project's MIT license. It contains no third-party recording or sample.

The 240 ms mono PCM clip uses a softly attacked, damped descending tone with
a quiet second harmonic and filtered air texture. Format: 16-bit, 32 kHz,
15,404 bytes. The sample starts and ends at zero; its peak is -8 dBFS.

macOS plays it through the already linked AppKit framework at 35% volume.
One sound object is loaded on the first enabled UI action and reused. An
already playing sound is not queued or overlapped. The saved interface-sounds
switch is checked before calling the native player. Gradient dragging only
signals its committed change. Automated package checks remain silent.
