const rl = @import("raylib");

/// Render a placeholder waveform visualization.
/// Will be replaced with real timecode/track waveform rendering when audio is connected.
pub fn renderPlaceholder(x: i32, y: i32, width: i32, height: i32) void {
    const center_y = y + @divTrunc(height, 2);
    rl.drawLine(x, center_y, x + width, center_y, rl.Color.init(60, 60, 80, 255));
    rl.drawText("Waveform", x + @divTrunc(width, 2) - 30, center_y - 7, 14, rl.Color.init(80, 80, 100, 255));
}

/// Render a timecode signal waveform from a buffer of sample data.
pub fn renderTimecodeSignal(
    samples: []const f32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) void {
    if (samples.len == 0) {
        renderPlaceholder(x, y, width, height);
        return;
    }

    const center_y: f32 = @as(f32, @floatFromInt(y)) + @as(f32, @floatFromInt(height)) / 2.0;
    const half_height: f32 = @as(f32, @floatFromInt(height)) / 2.0;

    const step: f32 = @as(f32, @floatFromInt(samples.len)) / @as(f32, @floatFromInt(width));
    var prev_x: f32 = @floatFromInt(x);
    var prev_y: f32 = center_y;

    var i: usize = 0;
    while (i < @as(usize, @intCast(width))) : (i += 1) {
        const sample_idx: usize = @intFromFloat(@as(f32, @floatFromInt(i)) * step);
        if (sample_idx >= samples.len) break;

        const sample_val = samples[sample_idx];
        const cur_x: f32 = @as(f32, @floatFromInt(x)) + @as(f32, @floatFromInt(i));
        const cur_y: f32 = center_y - sample_val * half_height * 0.8;

        rl.drawLine(
            @intFromFloat(prev_x),
            @intFromFloat(prev_y),
            @intFromFloat(cur_x),
            @intFromFloat(cur_y),
            rl.Color.init(80, 180, 255, 255),
        );

        prev_x = cur_x;
        prev_y = cur_y;
    }
}

/// Render a track waveform overview showing the full track with position indicator.
pub fn renderTrackOverview(
    samples: []const f32,
    position: f64,
    duration: f64,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) void {
    if (samples.len == 0 or duration <= 0.0) {
        renderPlaceholder(x, y, width, height);
        return;
    }

    renderTimecodeSignal(samples, x, y, width, height);

    const pos_ratio: f32 = @floatCast(position / duration);
    const marker_x: i32 = x + @as(i32, @intFromFloat(pos_ratio * @as(f32, @floatFromInt(width))));
    rl.drawLine(marker_x, y, marker_x, y + height, rl.Color.init(255, 100, 100, 255));
}
