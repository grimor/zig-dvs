const std = @import("std");
const lfsr_mod = @import("lfsr.zig");
const lut_mod = @import("lut.zig");
const pitch_mod = @import("pitch.zig");
const formats = @import("formats.zig");

/// Minimum consecutive valid LFSR bits before trusting position.
const VALID_BITS: u32 = 24;

/// If no primary zero-crossing for this long, treat platter as stopped and decay pitch.
const STALL_AFTER_SEC: f64 = 0.090;
/// Time constant for pitch decay to zero when stalled (seconds).
const STOP_DECAY_TAU_SEC: f64 = 0.048;

/// Below this carrier hint, pitch observations are heavily damped (weak signal jitter).
const CARRIER_WEAK: f64 = 0.014;
/// Above this, full responsiveness (scale → 1).
const CARRIER_STRONG: f64 = 0.052;

/// State of a single audio channel in the timecoder.
const ChannelState = struct {
    positive: bool,
    swapped: bool,
    zero: f64,
    crossing_ticker: u32,

    fn init() ChannelState {
        return .{
            .positive = false,
            .swapped = false,
            .zero = 0.0,
            .crossing_ticker = 0,
        };
    }
};

/// Core timecode decoder.
///
/// Processes stereo PCM input from a control vinyl/CD and extracts:
/// - Playback direction (forwards/backwards)
/// - Pitch (playback speed relative to reference)
/// - Absolute position on the control record
///
/// Implements the full decoding pipeline:
/// DC removal -> zero-crossing detection -> direction detection ->
/// bit extraction -> LFSR validation -> LUT position lookup
pub const Timecoder = struct {
    def: *const formats.TimecodeDef,
    sample_rate: u32,
    speed: f64,
    dt: f64,
    zero_alpha: f64,
    threshold: f64,

    forwards: bool,
    primary: ChannelState,
    secondary: ChannelState,

    pitch: pitch_mod.PitchFilter,
    crossing_dt: f64,
    /// Expected time between primary crossings at reference speed.
    expected_crossing_dt: f64,
    ref_level: f64,
    bitstream: u32,
    timecode: u32,
    valid_counter: u32,
    timecode_ticker: u32,
    mon: [2]f32,

    lut: ?lut_mod.Lut,
    prev_sample: [2]f64,

    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        def: *const formats.TimecodeDef,
        sample_rate: u32,
        speed: f64,
    ) !Timecoder {
        const dt = 1.0 / @as(f64, @floatFromInt(sample_rate));

        var lut: ?lut_mod.Lut = null;
        if (def.bits <= 32) {
            var l = try lut_mod.Lut.init(allocator, def.length);
            const LfsrType = lfsr_mod.Lfsr(20);
            l.buildFromLfsr(
                20,
                LfsrType.Taps{def.seed[0]},
                LfsrType.Taps{def.taps[0]},
                def.length,
            );
            lut = l;
        }

        return .{
            .def = def,
            .sample_rate = sample_rate,
            .speed = speed,
            .dt = dt,
            .zero_alpha = 0.001,
            .threshold = 0.0,
            .forwards = true,
            .primary = ChannelState.init(),
            .secondary = ChannelState.init(),
            .pitch = pitch_mod.PitchFilter.init(),
            .crossing_dt = 0.0,
            .expected_crossing_dt = 1.0 / (def.resolution * 2.0),
            .ref_level = 0.0,
            .bitstream = 0,
            .timecode = 0,
            .valid_counter = 0,
            .timecode_ticker = 0,
            .mon = .{ 0, 0 },
            .lut = lut,
            .prev_sample = .{ 0.0, 0.0 },
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Timecoder) void {
        if (self.lut) |*l| {
            l.deinit();
        }
    }

    /// Submit a block of interleaved stereo PCM samples (i16) for decoding.
    pub fn submit(self: *Timecoder, pcm: []const i16, nframes: usize) void {
        var i: usize = 0;
        while (i < nframes) : (i += 1) {
            const left: f64 = @as(f64, @floatFromInt(pcm[i * 2])) / 32768.0;
            const right: f64 = @as(f64, @floatFromInt(pcm[i * 2 + 1])) / 32768.0;
            self.processSample(left, right);
        }
    }

    /// Submit a block of interleaved stereo PCM samples (f32) for decoding.
    pub fn submitF32(self: *Timecoder, pcm: []const f32, nframes: usize) void {
        var i: usize = 0;
        while (i < nframes) : (i += 1) {
            const left: f64 = @floatCast(pcm[i * 2]);
            const right: f64 = @floatCast(pcm[i * 2 + 1]);
            self.processSample(left, right);
        }
    }

    /// Process a single stereo sample pair.
    fn processSample(self: *Timecoder, raw_left: f64, raw_right: f64) void {
        self.crossing_dt += self.dt;

        var left = raw_left;
        var right = raw_right;

        if (self.def.demod == .offset) {
            const dl = left - self.prev_sample[0];
            const dr = right - self.prev_sample[1];
            self.prev_sample[0] = left;
            self.prev_sample[1] = right;
            left = dl;
            right = dr;
        }

        if (self.def.flags.switch_primary) {
            const tmp = left;
            left = right;
            right = tmp;
        }

        self.mon = .{ @floatCast(left), @floatCast(right) };

        self.updateChannel(&self.primary, left, false);
        self.updateChannel(&self.secondary, right, true);

        // While moving, crossings reset crossing_dt. When stopped, it grows unbounded — decay pitch.
        if (self.crossing_dt > STALL_AFTER_SEC) {
            const k = self.dt / STOP_DECAY_TAU_SEC;
            self.pitch.decayTowardZero(k);
            self.pitch.snapNearZero(0.017);
        }
    }

    /// Update a channel's zero-crossing state and trigger bit extraction on crossings.
    fn updateChannel(self: *Timecoder, ch: *ChannelState, sample: f64, is_secondary: bool) void {
        ch.zero += (sample - ch.zero) * self.zero_alpha;
        const centered = sample - ch.zero;

        const was_positive = ch.positive;
        ch.positive = centered > 0;

        if (was_positive != ch.positive) {
            ch.swapped = true;
            if (is_secondary) {
                self.onSecondaryCrossing(centered);
            } else {
                self.onPrimaryCrossing();
            }
            ch.crossing_ticker = 0;
        } else {
            ch.crossing_ticker +|= 1;
        }
    }

    /// Blend of ref_level + instant peaks — ref can lag when secondary crossings are sparse.
    fn carrierHint(self: *const Timecoder) f64 {
        const inst = @max(@abs(self.mon[0]), @abs(self.mon[1]));
        return @max(self.ref_level, inst * 0.48);
    }

    /// EMA scale 0..1 from carrier: weak → small updates (stable pitch), strong → full tracking.
    fn pitchSmoothingScale(level: f64) f64 {
        const t = std.math.clamp((level - CARRIER_WEAK) / (CARRIER_STRONG - CARRIER_WEAK), 0.0, 1.0);
        return 0.09 + 0.91 * t;
    }

    /// Called on each primary channel zero-crossing.
    /// Updates direction detection and pitch from the crossing interval.
    fn onPrimaryCrossing(self: *Timecoder) void {
        const both_positive = self.primary.positive == self.secondary.positive;
        if (self.def.flags.switch_polarity) {
            self.forwards = !both_positive;
        } else {
            self.forwards = both_positive;
        }

        if (self.crossing_dt > 0) {
            const direction: f64 = if (self.forwards) 1.0 else -1.0;
            var raw_pitch = direction * self.expected_crossing_dt / self.crossing_dt;
            // Noise / glitches can produce absurd intervals → metallic playback; clamp excursion.
            raw_pitch = std.math.clamp(raw_pitch, -3.5, 3.5);
            const scale = pitchSmoothingScale(self.carrierHint());
            self.pitch.observationScaled(raw_pitch, scale);
        }
        self.crossing_dt = 0.0;
    }

    /// Called on each secondary channel zero-crossing.
    /// Extracts a bit from the primary channel amplitude.
    fn onSecondaryCrossing(self: *Timecoder, _: f64) void {
        const primary_val = self.mon[0];
        const abs_primary = @abs(primary_val);

        self.ref_level += (abs_primary - self.ref_level) * 0.002;
        self.threshold = self.ref_level * 0.5;

        const bit: u1 = if (abs_primary > self.threshold) 1 else 0;

        if (self.forwards) {
            self.bitstream = (self.bitstream >> 1) | (@as(u32, bit) << (@as(u5, @intCast(self.def.bits - 1))));
        } else {
            self.bitstream = ((self.bitstream << 1) | @as(u32, bit)) & self.bitMask();
        }

        if (self.def.bits <= 32) {
            self.validateBit(bit);
        }

        self.timecode_ticker +|= 1;
    }

    /// Validate the extracted bit against the LFSR polynomial.
    fn validateBit(self: *Timecoder, _: u1) void {
        if (self.lut) |*l| {
            const pos = l.lookup(self.bitstream & self.bitMask());
            if (pos >= 0) {
                self.valid_counter +|= 1;
                if (self.valid_counter >= VALID_BITS) {
                    self.timecode = @intCast(pos);
                    self.timecode_ticker = 0;
                }
            } else {
                self.valid_counter = 0;
            }
        }
    }

    fn bitMask(self: *const Timecoder) u32 {
        if (self.def.bits >= 32) return 0xFFFFFFFF;
        return (@as(u32, 1) << @as(u5, @intCast(self.def.bits))) - 1;
    }

    /// Get the current absolute position on the control record.
    /// Returns null if position is not yet valid.
    pub fn getPosition(self: *const Timecoder) ?u32 {
        if (self.valid_counter >= VALID_BITS and self.timecode_ticker < self.sample_rate) {
            return self.timecode;
        }
        return null;
    }

    /// Get the elapsed time (in samples) since the last valid position reading.
    pub fn getPositionAge(self: *const Timecoder) u32 {
        return self.timecode_ticker;
    }

    /// Get the current pitch (playback speed relative to reference speed).
    /// 1.0 = normal speed, 2.0 = double speed, -1.0 = reverse.
    pub fn getPitch(self: *const Timecoder) f64 {
        const p = self.pitch.current() / self.speed;
        // Dead zone: wider when carrier is weak so tiny wobble reports as 0.
        const level = self.carrierHint();
        const dead: f64 = if (level < CARRIER_WEAK + 0.008) 0.048 else if (level < CARRIER_STRONG) 0.038 else 0.032;
        if (@abs(p) < dead) return 0.0;
        return p;
    }

    /// Return whether the record is playing forwards.
    pub fn isForwards(self: *const Timecoder) bool {
        return self.forwards;
    }

    /// Get the current monitoring samples (for signal display).
    pub fn getMonitor(self: *const Timecoder) [2]f32 {
        return self.mon;
    }

    /// Get signal quality as a ratio (0.0 = no signal, 1.0 = perfect).
    pub fn getSignalQuality(self: *const Timecoder) f64 {
        if (self.ref_level < 0.001) return 0.0;
        return @min(1.0, @as(f64, @floatFromInt(self.valid_counter)) / @as(f64, @floatFromInt(VALID_BITS)));
    }

    /// Envelope level from timecode carrier (secondary zero-crossing amplitude). Used to gate vinyl control.
    pub fn getCarrierLevel(self: *const Timecoder) f64 {
        return self.ref_level;
    }

    /// Get the number of consecutive valid LFSR bits decoded so far.
    pub fn getValidCounter(self: *const Timecoder) u32 {
        return self.valid_counter;
    }
};

test "Timecoder initializes without error" {
    const allocator = std.testing.allocator;
    var tc = try Timecoder.init(allocator, &formats.serato_cd, 44100, 1.0);
    defer tc.deinit();

    try std.testing.expect(tc.getPosition() == null);
    try std.testing.expectEqual(@as(f64, 0.0), tc.getPitch());
}
