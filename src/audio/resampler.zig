const std = @import("std");
const Track = @import("track.zig").Track;

/// Four-point Catmull-Rom cubic interpolation resampler.
///
/// Provides variable-speed playback by interpolating between samples
/// using cubic polynomials.
pub const Resampler = struct {
    position: f64,
    pitch: f64,

    pub fn init() Resampler {
        return .{
            .position = 0.0,
            .pitch = 1.0,
        };
    }

    /// Fill an output buffer with resampled audio from the track.
    /// `pitch` controls playback speed (1.0 = normal, 2.0 = double speed, etc.)
    pub fn process(
        self: *Resampler,
        track_data: *const Track,
        output: []f32,
        channels: u32,
    ) void {
        const frame_count = output.len / channels;
        var i: usize = 0;

        while (i < frame_count) : (i += 1) {
            for (0..channels) |ch| {
                output[i * channels + ch] = self.interpolateSample(track_data, ch);
            }
            self.position += self.pitch;
        }
    }

    /// Cubic interpolation (Catmull-Rom) for a single sample.
    fn interpolateSample(self: *const Resampler, track_data: *const Track, channel: usize) f32 {
        const pos = self.position;
        if (pos < 1.0 or pos >= @as(f64, @floatFromInt(track_data.frame_count)) - 2.0) {
            return 0.0;
        }

        const idx: usize = @intFromFloat(pos);
        const frac: f64 = pos - @as(f64, @floatFromInt(idx));

        const s0: f64 = @floatCast(track_data.getSample(idx -| 1, channel));
        const s1: f64 = @floatCast(track_data.getSample(idx, channel));
        const s2: f64 = @floatCast(track_data.getSample(idx + 1, channel));
        const s3: f64 = @floatCast(track_data.getSample(idx + 2, channel));

        const a0 = -0.5 * s0 + 1.5 * s1 - 1.5 * s2 + 0.5 * s3;
        const a1 = s0 - 2.5 * s1 + 2.0 * s2 - 0.5 * s3;
        const a2 = -0.5 * s0 + 0.5 * s2;
        const a3 = s1;

        const result = ((a0 * frac + a1) * frac + a2) * frac + a3;
        return @floatCast(result);
    }

    pub fn seek(self: *Resampler, frame: f64) void {
        self.position = frame;
    }

    pub fn setPitch(self: *Resampler, new_pitch: f64) void {
        self.pitch = new_pitch;
    }

    pub fn getPosition(self: *const Resampler) f64 {
        return self.position;
    }
};
