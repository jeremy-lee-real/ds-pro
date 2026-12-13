package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertEquals
import org.junit.Test

/** The probe Activity is launched by applicationId; its class stays in the Kotlin namespace. */
class ProbeActivityContractTest {
    @Test fun componentUsesApplicationIdButClassKeepsNamespace() {
        assertEquals("com.dspro.app", ProbeActivityContract.PACKAGE)
        assertEquals("io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundProbeActivity",
            ProbeActivityContract.ACTIVITY)
    }
}
