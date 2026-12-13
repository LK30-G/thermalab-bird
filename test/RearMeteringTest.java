// After :app:compileReleaseKotlin, run with java -cp <release classes>:<kotlin-stdlib.jar> test/RearMeteringTest.java
import static io.github.thezenox.thermalab.RearProbeKt.meteringBounds;
import java.util.Arrays;

class RearMeteringTest {
    static void check(int[] box, int x, int y, int radius) {
        int[] expected = {Math.max(0, x-radius), Math.max(0, y-radius),
                          Math.min(4000, x+radius), Math.min(3000, y+radius)};
        if (!Arrays.equals(box, expected)) {
            throw new AssertionError(Arrays.toString(box) + " vs " + Arrays.toString(expected));
        }
    }

    public static void main(String[] args) {
        // A 16:9 preview on a 4:3 sensor trims 375 px from top and bottom.
        int[][] corners = {{0,375}, {0,2625}, {4000,2625}, {4000,375}};
        for (int i=0; i<4; i++) {
            int[] point = corners[i];
            for (int zoom : new int[]{1,3,6,8}) {
                check(meteringBounds(0,0,i*90,4000,3000,16.0/9,zoom,true),
                      point[0],point[1],169);
                check(meteringBounds(0,0,i*90,4000,3000,16.0/9,zoom,false),
                      (int)Math.round(2000+(point[0]-2000.0)/zoom),
                      (int)Math.round(1500+(point[1]-1500.0)/zoom),
                      (int)Math.round(168.75/zoom));
                check(meteringBounds(.5,.5,i*90,4000,3000,4.0/3,zoom,false),
                      2000,1500,(int)Math.round(225.0/zoom));
            }
        }
        check(meteringBounds(.25,.75,90,4000,3000,1,1,false),2750,2250,225);
        System.out.println("49 metering rectangles passed");
    }
}
