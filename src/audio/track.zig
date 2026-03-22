const std = @import("std");
const c = @cImport({
    @cInclude("miniaudio.h");
});

/// A loaded audio track stored as a contiguous f32 sample buffer.
/// Supports loading from various audio formats via miniaudio's decoder.
pub const Track = struct {
    samples: []f32,
    sample_rate: u32,
    channels: u32,
    frame_count: u64,
    allocator: std.mem.Allocator,

    /// Load a track from an audio file path.
    pub fn load(allocator: std.mem.Allocator, path: []const u8) !Track {
        var decoder_config = c.ma_decoder_config_init(c.ma_format_f32, 2, 44100);
        var decoder: c.ma_decoder = undefined;

        const path_z = try allocator.dupeZ(u8, path);
        defer allocator.free(path_z);

        const result = c.ma_decoder_init_file(path_z.ptr, &decoder_config, &decoder);
        if (result != c.MA_SUCCESS) {
            return error.DecoderInitFailed;
        }
        defer _ = c.ma_decoder_uninit(&decoder);

        var frame_count: c.ma_uint64 = 0;
        const length_result = c.ma_decoder_get_length_in_pcm_frames(&decoder, &frame_count);
        if (length_result != c.MA_SUCCESS or frame_count == 0) {
            frame_count = 44100 * 600;
        }

        const total_samples: usize = @intCast(frame_count * 2);
        const samples = try allocator.alloc(f32, total_samples);
        errdefer allocator.free(samples);

        var frames_read: c.ma_uint64 = 0;
        const read_result = c.ma_decoder_read_pcm_frames(&decoder, samples.ptr, frame_count, &frames_read);
        if (read_result != c.MA_SUCCESS and frames_read == 0) {
            return error.DecoderReadFailed;
        }

        return .{
            .samples = samples[0 .. @as(usize, @intCast(frames_read)) * 2],
            .sample_rate = decoder_config.sampleRate,
            .channels = decoder_config.channels,
            .frame_count = frames_read,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Track) void {
        self.allocator.free(self.samples);
    }

    /// Get a sample at a given frame index and channel.
    /// Returns 0 if out of bounds.
    pub fn getSample(self: *const Track, frame: usize, channel: usize) f32 {
        const idx = frame * self.channels + channel;
        if (idx >= self.samples.len) return 0.0;
        return self.samples[idx];
    }

    /// Get the duration in seconds.
    pub fn getDuration(self: *const Track) f64 {
        return @as(f64, @floatFromInt(self.frame_count)) / @as(f64, @floatFromInt(self.sample_rate));
    }
};
