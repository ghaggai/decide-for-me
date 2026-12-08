package com.ghaggai.decideforme

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

object Beacon {
    private val addresses = listOf(
        "https://random.colorado.edu/api/curbyq/round/latest",
        "https://random.colorado.edu/api/chains/bafyriqhijw5soalbtppuwwjbskfiriqy6swa5qd5trgbzx4nypnu7mp7iyhx7m2iin2nxnglmngvjgirzb7bvlisxq3uygoik7ozbybxnftiw/pulses/latest",
    )

    /** Blocking: call off the main thread. Null means "use the phone's randomness only". */
    fun fetch(): Pulse? {
        for (address in addresses) {
            var connection: HttpURLConnection? = null
            try {
                connection = URL(address).openConnection() as HttpURLConnection
                connection.connectTimeout = 4000
                connection.readTimeout = 4000
                connection.useCaches = false
                if (connection.responseCode != 200) continue
                val body = connection.inputStream.bufferedReader().use { it.readText() }
                Logic.parse(body)?.let { return it }
            } catch (e: IOException) {
                // Try the next address.
            } finally {
                connection?.disconnect()
            }
        }
        return null
    }
}
