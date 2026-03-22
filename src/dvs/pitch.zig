/// Exponential smoothing filter for tracking pitch from zero-crossing intervals.
///
/// Receives raw pitch observations (speed ratio) computed from the ratio of
/// expected vs actual inter-crossing time. Smooths them via an EMA to produce
/// a stable pitch signal suitable for scratching and steady playback.
pub const PitchFilter = struct {
    v: f64,

    const SMOOTHING: f64 = 0.02;

    pub fn init() PitchFilter {
        return .{ .v = 0.0 };
    }

    /// Feed a raw pitch observation (speed ratio: 1.0 = normal, 2.0 = double, -1.0 = reverse).
    pub fn observation(self: *PitchFilter, raw_pitch: f64) void {
        self.v += SMOOTHING * (raw_pitch - self.v);
    }

    /// Same as `observation` but scales the EMA step (`scale` 0…1). Low scale = stable on weak / noisy input.
    pub fn observationScaled(self: *PitchFilter, raw_pitch: f64, scale: f64) void {
        const s = SMOOTHING * std.math.clamp(scale, 0.07, 1.0);
        self.v += s * (raw_pitch - self.v);
    }

    /// Exponential decay toward 0. `k` is typically `dt / tau` (sample period / time constant).
    pub fn decayTowardZero(self: *PitchFilter, k: f64) void {
        if (self.v == 0.0) return;
        self.v += k * (0.0 - self.v);
    }

    /// Kill residual EMI / float noise after decay.
    pub fn snapNearZero(self: *PitchFilter, threshold: f64) void {
        if (@abs(self.v) < threshold) self.v = 0.0;
    }

    /// Return the current smoothed pitch estimate.
    pub fn current(self: *const PitchFilter) f64 {
        return self.v;
    }

    /// Reset the filter to zero.
    pub fn reset(self: *PitchFilter) void {
        self.v = 0.0;
    }
};

const std = @import("std");

test "PitchFilter converges to 1.0 at normal speed" {
    var pitch = PitchFilter.init();
    for (0..200) |_| {
        pitch.observation(1.0);
    }
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), pitch.current(), 0.05);
}

test "PitchFilter converges to -1.0 in reverse" {
    var pitch = PitchFilter.init();
    for (0..200) |_| {
        pitch.observation(-1.0);
    }
    try std.testing.expectApproxEqAbs(@as(f64, -1.0), pitch.current(), 0.05);
}

test "PitchFilter starts at zero" {
    const pitch = PitchFilter.init();
    try std.testing.expectEqual(@as(f64, 0.0), pitch.current());
}
