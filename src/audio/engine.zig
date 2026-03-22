const std = @import("std");
const c = @cImport({
    @cInclude("miniaudio.h");
});

const OUTPUT_CHANNELS: u32 = 2;
const OUTPUT_SAMPLE_RATE: u32 = 44100;
const PERIOD_SIZE: u32 = 512;
const CAPTURE_CHANNELS: u32 = 2;
const CAPTURE_BUF_SIZE: usize = 16384;

/// Seconds to pull playhead onto timecode target (smaller = snappier).
const SYNC_TIME: f64 = 0.12;
/// Even faster correction when stylus is already slow (reduces “coast” after stop).
const SYNC_TIME_FAST: f64 = 0.035;
/// Below this |tc_pitch|, skip drift integration — follow reported pitch directly.
const CREEP_GATE: f64 = 0.12;
const SKIP_THRESHOLD: f64 = 1.0 / 8.0;
/// Below this |pitch|, treat as stopped (was 0.05; raised to reject EMI bleed).
const MIN_PLAY_PITCH: f64 = 0.068;
/// Linear interp: valid while idx + 1 < frame_count.
const POS_EPS: f64 = 1e-6;
/// Smooth reported pitch inside the audio callback (reduces zipper / metallic bursts).
const PITCH_SMOOTH: f64 = 0.19;
const PITCH_SMOOTH_REV: f64 = 0.36;

/// Per-deck audio slot used by the audio callback thread.
pub const DeckSlot = struct {
    samples: ?[*]const f32 = null,
    sample_count: usize = 0,
    frame_count: u64 = 0,
    channels: u32 = 2,
    sample_rate: u32 = OUTPUT_SAMPLE_RATE,

    position: f64 = 0.0,
    pitch: f64 = 1.0,
    /// Low-passed copy of `pitch` used for advancing `position` (per output sample).
    pitch_smooth: f64 = 0.0,
    playing: bool = false,
    volume: f32 = 0.8,

    tc_target_pos: f64 = 0.0,
    tc_pitch: f64 = 0.0,
    tc_active: bool = false,
    /// When false, use pitch only (relative playback); no snap to absolute timecode.
    tc_have_absolute: bool = false,

    fn getSample(self: *const DeckSlot, frame: usize, channel: usize) f32 {
        const s = self.samples orelse return 0.0;
        const idx = frame * self.channels + channel;
        if (idx >= self.sample_count) return 0.0;
        return s[idx];
    }

    fn syncToTimecode(self: *DeckSlot) void {
        if (!self.tc_active or self.samples == null) return;

        if (self.tc_have_absolute) {
            const sr: f64 = @floatFromInt(self.sample_rate);
            const drift = self.tc_target_pos - self.position;
            const drift_sec = drift / sr;

            if (@abs(self.tc_pitch) < CREEP_GATE) {
                // Stopped or barely moving: don’t hunt on tiny timecode drift.
                self.pitch = self.tc_pitch;
            } else if (@abs(drift_sec) > SKIP_THRESHOLD) {
                self.position = @max(0.0, self.tc_target_pos);
                // Snap direction to stylus (signed).
                self.pitch = self.tc_pitch;
            } else {
                const sync_time = if (@abs(self.tc_pitch) < 0.35) SYNC_TIME_FAST else SYNC_TIME;
                const correction = drift / (sync_time * sr);
                const mag = @abs(self.tc_pitch) * (1.0 + correction);
                self.pitch = signedMag(mag, self.tc_pitch);
            }
        } else {
            // No absolute timecode lock yet (or stale): signed speed matches stylus direction.
            self.pitch = self.tc_pitch;
        }

        self.playing = @abs(self.tc_pitch) > MIN_PLAY_PITCH;

        if (!self.playing) self.pitch_smooth = 0.0;

        clampPositionToTrack(self);
    }

    fn clampPositionToTrack(self: *DeckSlot) void {
        if (self.samples == null or self.frame_count < 2) {
            self.position = @max(0.0, self.position);
            return;
        }
        const end_pos: f64 = @floatFromInt(self.frame_count);
        const hi = @max(0.0, end_pos - 1.0 - POS_EPS);
        self.position = std.math.clamp(self.position, 0.0, hi);
    }

    /// `magnitude` >= 0; result has the sign of `sign_source` (or 0 if that is 0).
    fn signedMag(magnitude: f64, sign_source: f64) f64 {
        if (sign_source > 0.0) return magnitude;
        if (sign_source < 0.0) return -magnitude;
        return 0.0;
    }

    fn mixInto(self: *DeckSlot, output: []f32, frames: u32) void {
        if (!self.playing or self.samples == null) return;

        const end_pos: f64 = @floatFromInt(self.frame_count);
        const max_pos = @max(0.0, end_pos - 1.0 - POS_EPS);

        var i: u32 = 0;
        while (i < frames) : (i += 1) {
            // Never let the playhead go before sample 0 (avoids bad idx / stuck mute).
            self.position = @max(0.0, self.position);
            const pos = self.position;

            // Smooth pitch every output sample (avoids step changes from the GUI thread).
            var alpha = PITCH_SMOOTH;
            if (self.pitch * self.pitch_smooth < 0.0) alpha = PITCH_SMOOTH_REV;
            self.pitch_smooth += alpha * (self.pitch - self.pitch_smooth);
            if (@abs(self.pitch) < MIN_PLAY_PITCH) {
                self.pitch_smooth *= 0.72;
            }
            const use_pitch = self.pitch_smooth;

            // Past end of linear segment: mute or hold (vinyl can sit on the end).
            if (pos >= max_pos) {
                if (!self.tc_active) {
                    self.playing = false;
                    self.position = 0.0;
                    self.pitch_smooth = 0.0;
                    break;
                }
                self.position = max_pos;
                continue;
            }

            // Warm up at file start (both directions).
            if (pos < 1.0) {
                self.position += use_pitch;
                if (self.position < 0.0) self.position = 0.0;
                continue;
            }

            const idx: usize = @intFromFloat(pos);
            const frac: f64 = pos - @as(f64, @floatFromInt(idx));
            const idx_next = idx + 1;
            if (idx_next >= self.frame_count) {
                if (!self.tc_active) {
                    self.playing = false;
                    self.position = 0.0;
                    self.pitch_smooth = 0.0;
                    break;
                }
                self.position = max_pos;
                continue;
            }

            // Linear interpolation — cubic was ringing on fast reversals (“metallic” scratch).
            for (0..OUTPUT_CHANNELS) |ch| {
                const s1: f64 = @floatCast(self.getSample(idx, ch));
                const s2: f64 = @floatCast(self.getSample(idx_next, ch));
                const sample: f32 = @floatCast(s1 + frac * (s2 - s1));
                output[i * OUTPUT_CHANNELS + ch] += sample * self.volume;
            }

            self.position += use_pitch;
            if (self.position < 0.0) self.position = 0.0;
        }
    }
};

/// Input signal levels from the capture device.
pub const InputLevels = struct {
    left: f32 = 0,
    right: f32 = 0,

    pub fn peak(self: InputLevels) f32 {
        return @max(self.left, self.right);
    }
};

/// Manages miniaudio playback and capture devices, mixing audio from two deck
/// slots for output and monitoring input signal levels from a capture device.
pub const PlaybackEngine = struct {
    context: c.ma_context,
    context_initialized: bool,

    device: c.ma_device,
    device_initialized: bool,
    decks: [2]DeckSlot,
    mutex: std.Thread.Mutex,

    capture_device: c.ma_device,
    capture_initialized: bool,
    input_level_l: f32,
    input_level_r: f32,
    capture_mutex: std.Thread.Mutex,

    capture_buf: [CAPTURE_BUF_SIZE]f32,
    capture_buf_len: usize,

    pub fn init() PlaybackEngine {
        return .{
            .context = undefined,
            .context_initialized = false,
            .device = undefined,
            .device_initialized = false,
            .decks = .{ .{}, .{} },
            .mutex = .{},
            .capture_device = undefined,
            .capture_initialized = false,
            .input_level_l = 0,
            .input_level_r = 0,
            .capture_mutex = .{},
            .capture_buf = [_]f32{0} ** CAPTURE_BUF_SIZE,
            .capture_buf_len = 0,
        };
    }

    pub fn initContext(self: *PlaybackEngine) void {
        if (self.context_initialized) return;
        if (c.ma_context_init(null, 0, null, &self.context) == c.MA_SUCCESS) {
            self.context_initialized = true;
        }
    }

    fn ensureContext(self: *PlaybackEngine) !void {
        if (!self.context_initialized) {
            self.initContext();
            if (!self.context_initialized) return error.ContextInitFailed;
        }
    }

    // --- Playback device ---

    pub fn startDevice(self: *PlaybackEngine, device_id_ptr: ?*const anyopaque) !void {
        self.stopDevice();
        try self.ensureContext();

        var config = c.ma_device_config_init(c.ma_device_type_playback);
        config.playback.format = c.ma_format_f32;
        config.playback.channels = OUTPUT_CHANNELS;
        config.sampleRate = OUTPUT_SAMPLE_RATE;
        config.periodSizeInFrames = PERIOD_SIZE;
        config.dataCallback = playbackCallback;
        config.pUserData = self;

        if (device_id_ptr) |id| {
            config.playback.pDeviceID = @ptrCast(@alignCast(id));
        }

        if (c.ma_device_init(&self.context, &config, &self.device) != c.MA_SUCCESS) {
            return error.DeviceInitFailed;
        }
        self.device_initialized = true;

        if (c.ma_device_start(&self.device) != c.MA_SUCCESS) {
            c.ma_device_uninit(&self.device);
            self.device_initialized = false;
            return error.DeviceStartFailed;
        }
    }

    pub fn stopDevice(self: *PlaybackEngine) void {
        if (self.device_initialized) {
            _ = c.ma_device_stop(&self.device);
            c.ma_device_uninit(&self.device);
            self.device_initialized = false;
        }
    }

    // --- Capture device ---

    pub fn startCapture(self: *PlaybackEngine, device_id_ptr: ?*const anyopaque) !void {
        self.stopCapture();
        try self.ensureContext();

        var config = c.ma_device_config_init(c.ma_device_type_capture);
        config.capture.format = c.ma_format_f32;
        config.capture.channels = CAPTURE_CHANNELS;
        config.sampleRate = OUTPUT_SAMPLE_RATE;
        config.periodSizeInFrames = PERIOD_SIZE;
        config.dataCallback = captureCallback;
        config.pUserData = self;

        if (device_id_ptr) |id| {
            config.capture.pDeviceID = @ptrCast(@alignCast(id));
        }

        if (c.ma_device_init(&self.context, &config, &self.capture_device) != c.MA_SUCCESS) {
            return error.CaptureInitFailed;
        }
        self.capture_initialized = true;

        if (c.ma_device_start(&self.capture_device) != c.MA_SUCCESS) {
            c.ma_device_uninit(&self.capture_device);
            self.capture_initialized = false;
            return error.CaptureStartFailed;
        }
    }

    pub fn stopCapture(self: *PlaybackEngine) void {
        if (self.capture_initialized) {
            _ = c.ma_device_stop(&self.capture_device);
            c.ma_device_uninit(&self.capture_device);
            self.capture_initialized = false;
        }
        self.capture_mutex.lock();
        self.input_level_l = 0;
        self.input_level_r = 0;
        self.capture_buf_len = 0;
        self.capture_mutex.unlock();
    }

    pub fn getInputLevels(self: *PlaybackEngine) InputLevels {
        self.capture_mutex.lock();
        defer self.capture_mutex.unlock();
        return .{ .left = self.input_level_l, .right = self.input_level_r };
    }

    /// Drain buffered captured audio. Returns the number of f32 samples copied.
    /// The returned data is interleaved stereo (L, R, L, R, ...).
    pub fn drainCapturedAudio(self: *PlaybackEngine, out: []f32) usize {
        self.capture_mutex.lock();
        defer self.capture_mutex.unlock();
        const n = @min(self.capture_buf_len, out.len);
        @memcpy(out[0..n], self.capture_buf[0..n]);
        self.capture_buf_len = 0;
        return n;
    }

    // --- Lifecycle ---

    pub fn deinit(self: *PlaybackEngine) void {
        self.stopCapture();
        self.stopDevice();
        if (self.context_initialized) {
            _ = c.ma_context_uninit(&self.context);
            self.context_initialized = false;
        }
    }

    // --- Deck control ---

    pub fn setDeckTrack(
        self: *PlaybackEngine,
        deck_id: usize,
        samples: [*]const f32,
        sample_count: usize,
        frame_count: u64,
        sample_rate: u32,
        channels: u32,
    ) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var slot = &self.decks[deck_id];
        slot.samples = samples;
        slot.sample_count = sample_count;
        slot.frame_count = frame_count;
        slot.sample_rate = sample_rate;
        slot.channels = channels;
        slot.position = 0.0;
        slot.pitch_smooth = 0.0;
    }

    pub fn clearDeckTrack(self: *PlaybackEngine, deck_id: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var slot = &self.decks[deck_id];
        slot.playing = false;
        slot.samples = null;
        slot.sample_count = 0;
        slot.frame_count = 0;
        slot.position = 0.0;
        slot.pitch_smooth = 0.0;
        slot.tc_active = false;
        slot.tc_have_absolute = false;
    }

    pub fn setDeckPlaying(self: *PlaybackEngine, deck_id: usize, playing: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.decks[deck_id].playing = playing;
    }

    pub fn isDeckPlaying(self: *PlaybackEngine, deck_id: usize) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.decks[deck_id].playing;
    }

    pub fn seekDeck(self: *PlaybackEngine, deck_id: usize, position_seconds: f64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const sr: f64 = @floatFromInt(self.decks[deck_id].sample_rate);
        self.decks[deck_id].position = position_seconds * sr;
    }

    pub fn getDeckPositionSeconds(self: *PlaybackEngine, deck_id: usize) f64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const sr: f64 = @floatFromInt(self.decks[deck_id].sample_rate);
        if (sr == 0) return 0.0;
        // Clamp for UI when scratching before file start.
        return @max(0.0, self.decks[deck_id].position / sr);
    }

    /// Set vinyl control for a deck. Called from the GUI after running the Timecoder.
    /// When `has_absolute_position` is true, `target_pos` is the playhead in frames (sync).
    /// When false, only `tc_pitch` is used so playback still follows the stylus without LFSR lock.
    pub fn setDeckVinyl(self: *PlaybackEngine, deck_id: usize, target_pos: f64, tc_pitch: f64, has_absolute_position: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var slot = &self.decks[deck_id];
        slot.tc_target_pos = target_pos;
        slot.tc_pitch = tc_pitch;
        slot.tc_have_absolute = has_absolute_position;
        slot.tc_active = true;
    }

    pub fn setDeckVinylActive(self: *PlaybackEngine, deck_id: usize, active: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.decks[deck_id].tc_active = active;
        if (!active) {
            self.decks[deck_id].playing = false;
            self.decks[deck_id].pitch_smooth = 0.0;
        }
    }

    // --- Audio callbacks ---

    fn playbackCallback(
        device: ?*c.ma_device,
        output_ptr: ?*anyopaque,
        _: ?*const anyopaque,
        frame_count: c.ma_uint32,
    ) callconv(.c) void {
        const self: *PlaybackEngine = @ptrCast(@alignCast(device.?.pUserData));
        const out: [*]f32 = @ptrCast(@alignCast(output_ptr orelse return));
        const total = frame_count * OUTPUT_CHANNELS;
        const output = out[0..total];

        @memset(output, 0);

        self.mutex.lock();
        defer self.mutex.unlock();

        for (&self.decks) |*slot| {
            slot.syncToTimecode();
            slot.mixInto(output, frame_count);
        }
    }

    const DECAY: f32 = 0.92;

    fn captureCallback(
        device: ?*c.ma_device,
        _: ?*anyopaque,
        input_ptr: ?*const anyopaque,
        frame_count: c.ma_uint32,
    ) callconv(.c) void {
        const self: *PlaybackEngine = @ptrCast(@alignCast(device.?.pUserData));
        const inp: [*]const f32 = @ptrCast(@alignCast(input_ptr orelse return));
        const total_samples = frame_count * CAPTURE_CHANNELS;

        var peak_l: f32 = 0;
        var peak_r: f32 = 0;

        var i: u32 = 0;
        while (i < frame_count) : (i += 1) {
            const l = @abs(inp[i * CAPTURE_CHANNELS]);
            const r = @abs(inp[i * CAPTURE_CHANNELS + 1]);
            peak_l = @max(peak_l, l);
            peak_r = @max(peak_r, r);
        }

        self.capture_mutex.lock();
        defer self.capture_mutex.unlock();
        self.input_level_l = @max(peak_l, self.input_level_l * DECAY);
        self.input_level_r = @max(peak_r, self.input_level_r * DECAY);

        const space = CAPTURE_BUF_SIZE - self.capture_buf_len;
        const copy_len = @min(total_samples, space);
        @memcpy(self.capture_buf[self.capture_buf_len .. self.capture_buf_len + copy_len], inp[0..copy_len]);
        self.capture_buf_len += copy_len;
    }
};
