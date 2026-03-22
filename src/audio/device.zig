const std = @import("std");
const c = @cImport({
    @cInclude("miniaudio.h");
});

const MAX_DEVICE_NAME = 256;
const MAX_DEVICES = 64;

/// Information about a single audio device.
pub const DeviceInfo = struct {
    name: [MAX_DEVICE_NAME]u8,
    name_len: usize,
    id: c.ma_device_id,
    is_default: bool,

    pub fn getName(self: *const DeviceInfo) [:0]const u8 {
        return @ptrCast(self.name[0..self.name_len :0]);
    }
};

/// Enumerates available audio capture and playback devices via miniaudio.
pub const DeviceEnumerator = struct {
    context: c.ma_context,
    capture_devices: [MAX_DEVICES]DeviceInfo,
    playback_devices: [MAX_DEVICES]DeviceInfo,
    capture_count: usize,
    playback_count: usize,
    initialized: bool,

    pub fn init() DeviceEnumerator {
        return .{
            .context = undefined,
            .capture_devices = undefined,
            .playback_devices = undefined,
            .capture_count = 0,
            .playback_count = 0,
            .initialized = false,
        };
    }

    /// Initialize the miniaudio context and scan for devices.
    pub fn enumerate(self: *DeviceEnumerator) !void {
        if (self.initialized) {
            _ = c.ma_context_uninit(&self.context);
            self.initialized = false;
        }

        const result = c.ma_context_init(null, 0, null, &self.context);
        if (result != c.MA_SUCCESS) {
            return error.ContextInitFailed;
        }
        self.initialized = true;

        var p_playback_infos: [*c]c.ma_device_info = undefined;
        var playback_count: c.ma_uint32 = 0;
        var p_capture_infos: [*c]c.ma_device_info = undefined;
        var capture_count: c.ma_uint32 = 0;

        const dev_result = c.ma_context_get_devices(
            &self.context,
            &p_playback_infos,
            &playback_count,
            &p_capture_infos,
            &capture_count,
        );
        if (dev_result != c.MA_SUCCESS) {
            return error.DeviceEnumerationFailed;
        }

        self.playback_count = @min(@as(usize, @intCast(playback_count)), MAX_DEVICES);
        if (p_playback_infos) |infos| {
            for (0..self.playback_count) |i| {
                self.playback_devices[i] = deviceInfoFromMa(@ptrCast(&infos[i]), i == 0);
            }
        }

        self.capture_count = @min(@as(usize, @intCast(capture_count)), MAX_DEVICES);
        if (p_capture_infos) |infos| {
            for (0..self.capture_count) |i| {
                self.capture_devices[i] = deviceInfoFromMa(@ptrCast(&infos[i]), i == 0);
            }
        }
    }

    pub fn deinit(self: *DeviceEnumerator) void {
        if (self.initialized) {
            _ = c.ma_context_uninit(&self.context);
            self.initialized = false;
        }
    }

    pub fn getCaptureDevices(self: *const DeviceEnumerator) []const DeviceInfo {
        return self.capture_devices[0..self.capture_count];
    }

    pub fn getPlaybackDevices(self: *const DeviceEnumerator) []const DeviceInfo {
        return self.playback_devices[0..self.playback_count];
    }
};

fn deviceInfoFromMa(ma_info: *const c.ma_device_info, is_default: bool) DeviceInfo {
    var info = DeviceInfo{
        .name = [_]u8{0} ** MAX_DEVICE_NAME,
        .name_len = 0,
        .id = ma_info.id,
        .is_default = is_default,
    };

    const src_name: [*]const u8 = @ptrCast(&ma_info.name);
    var len: usize = 0;
    while (len < MAX_DEVICE_NAME - 1 and src_name[len] != 0) : (len += 1) {
        info.name[len] = src_name[len];
    }
    info.name[len] = 0;
    info.name_len = len;

    return info;
}

/// Audio device abstraction over miniaudio.
///
/// Manages full-duplex audio I/O: captures timecode input from a turntable
/// and plays back resampled audio output simultaneously.
pub const AudioDevice = struct {
    device: c.ma_device,
    config: DeviceConfig,
    running: bool,
    input_callback: ?*const InputCallback,
    output_callback: ?*const OutputCallback,
    user_data: ?*anyopaque,

    pub const InputCallback = fn (frames: []const f32, frame_count: u32, user_data: ?*anyopaque) void;
    pub const OutputCallback = fn (frames: []f32, frame_count: u32, user_data: ?*anyopaque) void;

    pub const DeviceConfig = struct {
        sample_rate: u32 = 44100,
        channels: u32 = 2,
        buffer_size_frames: u32 = 256,
        capture_device_id: ?*const c.ma_device_id = null,
        playback_device_id: ?*const c.ma_device_id = null,
    };

    pub fn init(config: DeviceConfig) !AudioDevice {
        var self = AudioDevice{
            .device = undefined,
            .config = config,
            .running = false,
            .input_callback = null,
            .output_callback = null,
            .user_data = null,
        };

        var device_config = c.ma_device_config_init(c.ma_device_type_duplex);
        device_config.capture.format = c.ma_format_f32;
        device_config.capture.channels = @intCast(config.channels);
        device_config.playback.format = c.ma_format_f32;
        device_config.playback.channels = @intCast(config.channels);
        device_config.sampleRate = @intCast(config.sample_rate);
        device_config.periodSizeInFrames = @intCast(config.buffer_size_frames);
        device_config.dataCallback = audioCallback;
        device_config.pUserData = &self;

        if (config.capture_device_id) |cap_id| {
            device_config.capture.pDeviceID = cap_id;
        }
        if (config.playback_device_id) |play_id| {
            device_config.playback.pDeviceID = play_id;
        }

        const result = c.ma_device_init(null, &device_config, &self.device);
        if (result != c.MA_SUCCESS) {
            return error.DeviceInitFailed;
        }

        return self;
    }

    pub fn deinit(self: *AudioDevice) void {
        if (self.running) {
            self.stop() catch {};
        }
        c.ma_device_uninit(&self.device);
    }

    pub fn start(self: *AudioDevice) !void {
        const result = c.ma_device_start(&self.device);
        if (result != c.MA_SUCCESS) {
            return error.DeviceStartFailed;
        }
        self.running = true;
    }

    pub fn stop(self: *AudioDevice) !void {
        const result = c.ma_device_stop(&self.device);
        if (result != c.MA_SUCCESS) {
            return error.DeviceStopFailed;
        }
        self.running = false;
    }

    pub fn setInputCallback(self: *AudioDevice, callback: *const InputCallback, user_data: ?*anyopaque) void {
        self.input_callback = callback;
        self.user_data = user_data;
    }

    pub fn setOutputCallback(self: *AudioDevice, callback: *const OutputCallback, user_data: ?*anyopaque) void {
        self.output_callback = callback;
        self.user_data = user_data;
    }

    fn audioCallback(
        device: ?*c.ma_device,
        output_ptr: ?*anyopaque,
        input_ptr: ?*const anyopaque,
        frame_count: c.ma_uint32,
    ) callconv(.c) void {
        const self_ptr: *AudioDevice = @ptrCast(@alignCast(device.?.pUserData));

        if (self_ptr.input_callback) |cb| {
            if (input_ptr) |inp| {
                const total_samples = frame_count * self_ptr.config.channels;
                const input_slice: [*]const f32 = @ptrCast(@alignCast(inp));
                cb(input_slice[0..total_samples], frame_count, self_ptr.user_data);
            }
        }

        if (self_ptr.output_callback) |cb| {
            if (output_ptr) |out| {
                const total_samples = frame_count * self_ptr.config.channels;
                const output_slice: [*]f32 = @ptrCast(@alignCast(out));
                cb(output_slice[0..total_samples], frame_count, self_ptr.user_data);
            }
        }
    }
};
