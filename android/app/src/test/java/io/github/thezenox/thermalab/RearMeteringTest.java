package io.github.thezenox.thermalab;

import static io.github.thezenox.thermalab.RearProbeKt.meteringBounds;
import static org.junit.Assert.assertArrayEquals;

import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.junit.runners.Parameterized;

@RunWith(Parameterized.class)
public class RearMeteringTest {
    @Parameterized.Parameters(name = "{0}, rotation={3}, zoom={5}")
    public static List<Object[]> rectangles() {
        List<Object[]> cases = new ArrayList<>();
        // A 16:9 preview on a 4:3 sensor trims 375 px from top and bottom.
        int[][] corners = {{0, 375}, {0, 2625}, {4000, 2625}, {4000, 375}};
        for (int i = 0; i < corners.length; i++) {
            int[] point = corners[i];
            for (int zoom : new int[]{1, 3, 6, 8}) {
                cases.add(new Object[]{"corner with zoom ratio", 0.0, 0.0, i * 90, 16.0 / 9,
                        zoom, true, bounds(point[0], point[1], 169)});
                cases.add(new Object[]{"cropped corner", 0.0, 0.0, i * 90, 16.0 / 9,
                        zoom, false, bounds(
                                (int) Math.round(2000 + (point[0] - 2000.0) / zoom),
                                (int) Math.round(1500 + (point[1] - 1500.0) / zoom),
                                (int) Math.round(168.75 / zoom))});
                cases.add(new Object[]{"centre", .5, .5, i * 90, 4.0 / 3,
                        zoom, false, bounds(2000, 1500, (int) Math.round(225.0 / zoom))});
            }
        }
        cases.add(new Object[]{"asymmetric point", .25, .75, 90, 1.0, 1, false,
                bounds(2750, 2250, 225)});
        return cases;
    }

    private static int[] bounds(int x, int y, int radius) {
        return new int[]{Math.max(0, x - radius), Math.max(0, y - radius),
                Math.min(4000, x + radius), Math.min(3000, y + radius)};
    }

    private final double x, y, aspect;
    private final int rotation, zoom;
    private final boolean zoomRatio;
    private final int[] expected;

    public RearMeteringTest(String label, double x, double y, int rotation, double aspect,
            int zoom, boolean zoomRatio, int[] expected) {
        this.x = x;
        this.y = y;
        this.rotation = rotation;
        this.aspect = aspect;
        this.zoom = zoom;
        this.zoomRatio = zoomRatio;
        this.expected = expected;
    }

    @Test
    public void mapsPreviewPointToSensorBounds() {
        assertArrayEquals(expected, meteringBounds(x, y, rotation, 4000, 3000, aspect, zoom, zoomRatio));
    }
}
