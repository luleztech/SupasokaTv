package com.ayubu.supasoka

import android.content.Context
import android.net.ConnectivityManager
import android.net.DnsResolver
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.CancellationSignal
import android.util.Log
import okhttp3.Dns
import java.net.Inet4Address
import java.net.InetAddress
import java.net.Socket
import java.net.UnknownHostException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicReference
import javax.net.SocketFactory

/**
 * Home and café Wi‑Fi often stays the default route after it stops passing
 * traffic, or it answers DNS with an IPv6 address that never connects.
 * Mobile data on the same phone works because it is a different network.
 *
 * This picks a validated Wi‑Fi network when one exists, otherwise a validated
 * cellular network, and binds new sockets (Dart, OkHttp, WebView) to it.
 * DNS returns IPv4 as soon as the A records arrive and does not wait on AAAA.
 */
object ReachableNetwork {
    private const val TAG = "SupasokaNet"
    private const val DNS_A_WAIT_MS = 1200L
    private const val DNS_FALLBACK_WAIT_MS = 2000L

    private val callbackExecutor = Executors.newCachedThreadPool()
    private val lookupExecutor = Executors.newCachedThreadPool()

    @Volatile
    private var manager: ConnectivityManager? = null

    @Volatile
    private var chosen: Network? = null

    @Volatile
    private var cellularRequested = false

    private var cellularCallback: ConnectivityManager.NetworkCallback? = null

    fun install(context: Context) {
        val app = context.applicationContext
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return
        if (manager != null) {
            rebind(cm)
            return
        }
        manager = cm
        val watcher = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = rebind(cm)
            override fun onLost(network: Network) = rebind(cm)
            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) = rebind(cm)
        }
        val internet = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        cm.registerNetworkCallback(internet, watcher)
        rebind(cm)
    }

    fun active(): Network? = chosen

    val dns: Dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            if (hostname.isBlank()) throw UnknownHostException(hostname)
            val literal = parseLiteral(hostname)
            if (literal != null) return listOf(literal)

            val network = chosen
            val v4 = queryA(network, hostname)
            if (v4.isNotEmpty()) return v4
            return lookupFallback(network, hostname)
        }
    }

    /**
     * OkHttp sockets follow the network we picked, including after a later
     * switch from a dead Wi‑Fi link onto mobile data.
     */
    val socketFactory: SocketFactory = object : SocketFactory() {
        private fun current(): SocketFactory {
            return chosen?.socketFactory ?: SocketFactory.getDefault()
        }

        override fun createSocket(): Socket = current().createSocket()

        override fun createSocket(host: String, port: Int): Socket =
            current().createSocket(host, port)

        override fun createSocket(
            host: String,
            port: Int,
            localHost: InetAddress,
            localPort: Int,
        ): Socket = current().createSocket(host, port, localHost, localPort)

        override fun createSocket(host: InetAddress, port: Int): Socket =
            current().createSocket(host, port)

        override fun createSocket(
            address: InetAddress,
            port: Int,
            localAddress: InetAddress,
            localPort: Int,
        ): Socket = current().createSocket(address, port, localAddress, localPort)
    }

    private fun rebind(cm: ConnectivityManager) {
        val vpn = validated(cm, NetworkCapabilities.TRANSPORT_VPN)
        if (vpn != null) {
            releaseCellular(cm)
            apply(cm, null, "vpn")
            return
        }

        val wifi = validated(cm, NetworkCapabilities.TRANSPORT_WIFI)
        if (wifi != null) {
            releaseCellular(cm)
            apply(cm, wifi, "wifi")
            return
        }

        val cell = validated(cm, NetworkCapabilities.TRANSPORT_CELLULAR)
        if (cell != null) {
            apply(cm, cell, "cellular")
            return
        }

        // Wi‑Fi is connected but not validated. Ask for mobile data and do
        // not stay pinned to the dead Wi‑Fi route.
        requestCellular(cm)
        apply(cm, null, "none")
    }

    private fun apply(cm: ConnectivityManager, network: Network?, label: String) {
        if (network == chosen) return
        val bound = cm.bindProcessToNetwork(network)
        if (network != null && !bound) {
            cm.bindProcessToNetwork(null)
            chosen = null
            Log.w(TAG, "route=$label bind failed")
            return
        }
        chosen = network
        Log.i(TAG, "route=$label processBound=$bound")
    }

    private fun validated(cm: ConnectivityManager, transport: Int): Network? {
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (!caps.hasTransport(transport)) continue
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) continue
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)) continue
            return network
        }
        return null
    }

    private fun requestCellular(cm: ConnectivityManager) {
        if (cellularRequested) return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = rebind(cm)
            override fun onLost(network: Network) = rebind(cm)
            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) = rebind(cm)
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        try {
            cm.requestNetwork(request, callback)
            cellularCallback = callback
            cellularRequested = true
            Log.i(TAG, "requested cellular while Wi‑Fi has no internet")
        } catch (e: SecurityException) {
            Log.w(TAG, "cellular request denied: ${e.message}")
        } catch (e: RuntimeException) {
            Log.w(TAG, "cellular request failed: ${e.message}")
        }
    }

    private fun releaseCellular(cm: ConnectivityManager) {
        val callback = cellularCallback ?: return
        cellularCallback = null
        cellularRequested = false
        try {
            cm.unregisterNetworkCallback(callback)
        } catch (_: RuntimeException) {
        }
    }

    private fun parseLiteral(hostname: String): InetAddress? {
        val raw = hostname.removePrefix("[").removeSuffix("]")
        val ipv4 = raw.count { it == '.' } == 3 && raw.all { it.isDigit() || it == '.' }
        val ipv6 = raw.contains(':') && raw.all { it.isDigit() || it == ':' || it in 'a'..'f' || it in 'A'..'F' }
        if (!ipv4 && !ipv6) return null
        return try {
            InetAddress.getByName(raw)
        } catch (_: Exception) {
            null
        }
    }

    /** A records only. A broken AAAA answer must not delay this. */
    private fun queryA(network: Network?, hostname: String): List<InetAddress> {
        if (Build.VERSION.SDK_INT < 29) return emptyList()
        val latch = CountDownLatch(1)
        val found = AtomicReference<List<InetAddress>>(emptyList())
        val cancel = CancellationSignal()
        try {
            DnsResolver.getInstance().rawQuery(
                network,
                hostname,
                1,
                1,
                DnsResolver.FLAG_NO_RETRY,
                callbackExecutor,
                cancel,
                object : DnsResolver.Callback<ByteArray> {
                    override fun onAnswer(answer: ByteArray, rcode: Int) {
                        found.set(parseA(answer))
                        latch.countDown()
                    }

                    override fun onError(error: DnsResolver.DnsException) {
                        latch.countDown()
                    }
                },
            )
        } catch (_: Exception) {
            return emptyList()
        }
        if (!latch.await(DNS_A_WAIT_MS, TimeUnit.MILLISECONDS)) {
            cancel.cancel()
            return emptyList()
        }
        return found.get()
    }

    private fun lookupFallback(network: Network?, hostname: String): List<InetAddress> {
        val future = lookupExecutor.submit<List<InetAddress>> {
            val all = if (network != null) {
                network.getAllByName(hostname).toList()
            } else {
                InetAddress.getAllByName(hostname).toList()
            }
            val v4 = all.filterIsInstance<Inet4Address>()
            if (v4.isEmpty()) all else v4 + all.filter { it !is Inet4Address }
        }
        try {
            val result = future.get(DNS_FALLBACK_WAIT_MS, TimeUnit.MILLISECONDS)
            if (result.isEmpty()) throw UnknownHostException(hostname)
            return result
        } catch (e: TimeoutException) {
            future.cancel(true)
            throw UnknownHostException("DNS timeout for $hostname")
        } catch (e: Exception) {
            val cause = (e as? java.util.concurrent.ExecutionException)?.cause ?: e
            if (cause is UnknownHostException) throw cause
            throw UnknownHostException(hostname).apply { initCause(cause) }
        }
    }

    private fun parseA(packet: ByteArray): List<InetAddress> {
        if (packet.size < 12) return emptyList()
        val questions = u16(packet, 4)
        val answers = u16(packet, 6)
        var offset = 12
        repeat(questions) {
            offset = skipName(packet, offset)
            offset += 4
            if (offset > packet.size) return emptyList()
        }
        val found = ArrayList<InetAddress>(answers.coerceAtMost(8))
        repeat(answers) {
            if (offset >= packet.size) return found
            offset = skipName(packet, offset)
            if (offset + 10 > packet.size) return found
            val type = u16(packet, offset)
            val length = u16(packet, offset + 8)
            val data = offset + 10
            if (data + length > packet.size) return found
            if (type == 1 && length == 4) {
                found.add(InetAddress.getByAddress(packet.copyOfRange(data, data + 4)))
            }
            offset = data + length
        }
        return found
    }

    private fun skipName(packet: ByteArray, start: Int): Int {
        var index = start
        while (index < packet.size) {
            val length = packet[index].toInt() and 0xff
            if (length == 0) return index + 1
            if (length and 0xc0 == 0xc0) return index + 2
            index += length + 1
        }
        return index
    }

    private fun u16(packet: ByteArray, offset: Int): Int {
        if (offset + 1 >= packet.size) return 0
        return ((packet[offset].toInt() and 0xff) shl 8) or (packet[offset + 1].toInt() and 0xff)
    }
}
