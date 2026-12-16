package io.github.thezenox.thermalab;

import static org.junit.Assert.assertEquals;
import org.junit.Test;

public class RearPreviewSizeTest {
    @Test public void selectsOnlyAdvertisedStandardSizesForTelephoto() {
        int[] widths = {1278, 640, 1920, 1280};
        int[] heights = {720, 480, 1080, 720};
        assertEquals(3, RearPreviewSizeKt.rearPreviewIndex(widths, heights, false, true));
        assertEquals(1, RearPreviewSizeKt.rearPreviewIndex(widths, heights, true, true));
        assertEquals(1, RearPreviewSizeKt.rearPreviewIndex(
            new int[]{1278, 1024}, new int[]{720, 768}, false, true));
    }

    @Test public void keepsUnusualBasePreviewButRejectsUnsafeTrials() {
        assertEquals(0, RearPreviewSizeKt.rearPreviewIndex(
            new int[]{1080}, new int[]{1080}, false, false));
        assertEquals(-1, RearPreviewSizeKt.rearPreviewIndex(
            new int[]{1080, 0}, new int[]{1080, 0}, false, true));
        assertEquals(-1, RearPreviewSizeKt.rearPreviewIndex(
            new int[]{}, new int[]{}, true, false));
    }
}
