package app.omniroute.santiago.camera

import android.content.Context
import android.net.Uri
import androidx.exifinterface.media.ExifInterface
import androidx.test.core.app.ApplicationProvider
import java.awt.image.BufferedImage
import javax.imageio.ImageIO
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Android 8 uses BitmapFactory, which does not apply the camera's recorded orientation. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 27])
class LegacyPhotoTest {
    @get:Rule val files = TemporaryFolder()

    @Test
    fun thePickedPhotoIsUprightForRecognition() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val file = files.newFile("portrait.jpg")
        ImageIO.write(BufferedImage(120, 80, BufferedImage.TYPE_INT_RGB), "jpeg", file)
        ExifInterface(file).apply {
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            saveAttributes()
        }
        val bitmap = openPhoto(context, Uri.fromFile(file))
        assertEquals(80, bitmap.width)
        assertEquals(120, bitmap.height)
        bitmap.recycle()
    }
}
