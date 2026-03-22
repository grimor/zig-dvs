const std = @import("std");
const Track = @import("track.zig").Track;
const Resampler = @import("resampler.zig").Resampler;
const Timecoder = @import("../dvs/timecoder.zig").Timecoder;

/// Time window for gradual pitch correction (in seconds).
const SYNC_TIME: f64 = 0.5;

/// If drift exceeds this many seconds, seek instead of gradual correction.
const SKIP_THRESHOLD: f64 = 1.0 / 8.0;

/// Playback engine that synchronizes audio output with timecode input.
///
/// Reads position and pitch from a Timecoder, applies drift correction,
/// and fills output buffers with resampled audio from a loaded track.
pub const Player = struct {
    sample_rate: u32,
    sample_dt: f64,

    track: ?*const Track,
    timecoder: ?*const Timecoder,

    resampler: Resampler,
    position: f64,
    target_position: f64,
    sync_pitch: f64,
    volume: f64,

    timecode_control: bool,
    recalibrate: bool,

    pub fn init(sample_rate: u32) Player {
        return .{
            .sample_rate = sample_rate,
            .sample_dt = 1.0 / @as(f64, @floatFromInt(sample_rate)),
            .track = null,
            .timecoder = null,
            .resampler = Resampler.init(),
            .position = 0.0,
            .target_position = 0.0,
            .sync_pitch = 1.0,
            .volume = 1.0,
            .timecode_control = true,
            .recalibrate = false,
        };
    }

    pub fn setTrack(self: *Player, track_ptr: *const Track) void {
        self.track = track_ptr;
        self.position = 0.0;
        self.resampler.seek(0.0);
        self.recalibrate = true;
    }

    pub fn setTimecoder(self: *Player, tc: *const Timecoder) void {
        self.timecoder = tc;
        self.recalibrate = true;
    }

    /// Main entry point: fill `output` with resampled audio for the requested block.
    pub fn collect(self: *Player, output: []f32, frame_count: u32) void {
        const channels: u32 = 2;

        if (self.timecode_control) {
            self.syncToTimecode();
        }

        if (self.track) |t| {
            self.resampler.setPitch(self.getPitch() * self.sync_pitch);
            self.resampler.process(t, output[0 .. frame_count * channels], channels);
            self.position = self.resampler.getPosition();

            self.applyVolume(output[0 .. frame_count * channels]);
        } else {
            @memset(output[0 .. frame_count * channels], 0);
        }
    }

    /// Read position and pitch from the timecoder and set sync targets.
    fn syncToTimecode(self: *Player) void {
        const tc = self.timecoder orelse return;
        const t = self.track orelse return;

        const tc_position = tc.getPosition() orelse return;
        const tc_pitch = tc.getPitch();

        const when = @as(f64, @floatFromInt(tc.getPositionAge())) * self.sample_dt;

        const tc_pos_seconds = @as(f64, @floatFromInt(tc_position)) / tc.def.resolution;
        const extrapolated = tc_pos_seconds + tc_pitch * when;

        self.target_position = extrapolated * @as(f64, @floatFromInt(t.sample_rate));

        self.retarget();
    }

    /// Correct drift by adjusting sync_pitch or seeking if drift exceeds threshold.
    fn retarget(self: *Player) void {
        const difference = self.target_position - self.position;
        const diff_seconds = difference / @as(f64, @floatFromInt(self.sample_rate));

        if (@abs(diff_seconds) > SKIP_THRESHOLD) {
            self.position = self.target_position;
            self.resampler.seek(self.target_position);
            self.sync_pitch = 1.0;
        } else {
            self.sync_pitch = 1.0 + difference / (SYNC_TIME * @as(f64, @floatFromInt(self.sample_rate)));
        }
    }

    fn getPitch(self: *const Player) f64 {
        if (self.timecoder) |tc| {
            return tc.getPitch();
        }
        return 1.0;
    }

    fn applyVolume(self: *const Player, output: []f32) void {
        if (self.volume == 1.0) return;
        const vol: f32 = @floatCast(self.volume);
        for (output) |*sample| {
            sample.* *= vol;
        }
    }

    /// Get current playback position in seconds.
    pub fn getPositionSeconds(self: *const Player) f64 {
        if (self.track) |t| {
            return self.position / @as(f64, @floatFromInt(t.sample_rate));
        }
        return 0.0;
    }

    pub fn setVolume(self: *Player, vol: f64) void {
        self.volume = std.math.clamp(vol, 0.0, 1.0);
    }
};
