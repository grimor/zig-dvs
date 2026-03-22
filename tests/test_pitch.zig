const std = @import("std");
const dvs = @import("dvs");
const PitchFilter = dvs.pitch.PitchFilter;

test "PitchFilter initial state is zero" {
    const pf = PitchFilter.init();
    try std.testing.expectEqual(@as(f64, 0.0), pf.current());
}

test "PitchFilter converges to 1.0 at normal speed" {
    var pf = PitchFilter.init();
    for (0..200) |_| {
        pf.observation(1.0);
    }
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), pf.current(), 0.05);
}

test "PitchFilter responds to direction change" {
    var pf = PitchFilter.init();

    for (0..200) |_| {
        pf.observation(1.0);
    }
    try std.testing.expect(pf.current() > 0.9);

    for (0..400) |_| {
        pf.observation(-1.0);
    }
    try std.testing.expect(pf.current() < -0.9);
}

test "PitchFilter reset clears state" {
    var pf = PitchFilter.init();
    for (0..200) |_| {
        pf.observation(1.5);
    }

    pf.reset();
    try std.testing.expectEqual(@as(f64, 0.0), pf.current());
}

test "PitchFilter converges to 2.0 at double speed" {
    var pf = PitchFilter.init();
    for (0..300) |_| {
        pf.observation(2.0);
    }
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), pf.current(), 0.1);
}
