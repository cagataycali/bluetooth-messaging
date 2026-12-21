package technology.tiny.mesh

import kotlin.math.PI

/**
 * Where everybody goes in the drawing of the network. We are in the centre; a device that is reached
 * through one other device sits on the second ring, near the device that reaches it, and so on.
 * [Node.angle] is in radians; [lines] are pairs of IDs.
 */
class NetworkMap(
    val nodes: List<Node>,
    val lines: List<Pair<String, String>>,
    /** One known path per person, including both ends. A missing link means no path. */
    val paths: Map<String, List<String>> = emptyMap(),
) {
    data class Node(val id: String, val ring: Int, val angle: Double)
}

/** [hops]: devices between us and each peer. [neighbors]: who is connected to whom, as far as known. */
fun networkMap(me: String, hops: Map<String, Int>, neighbors: Map<String, List<String>>): NetworkMap {
    val lines = neighbors.flatMap { (a, all) -> all.map { b -> if (a < b) a to b else b to a } }
        .filter { (a, b) -> a != b && (a == me || a in hops) && (b == me || b in hops) }.distinct()
    val near = HashMap<String, MutableSet<String>>()
    for ((a, b) in lines) { near.getOrPut(a) { sortedSetOf() } += b; near.getOrPut(b) { sortedSetOf() } += a }

    fun ring(id: String) = if (id == me) 0 else hops.getValue(id) + 1
    // Everybody hangs on the device one ring further in, or on nobody if that is not known.
    val parent = hops.keys.associateWith { id -> near[id]?.firstOrNull { ring(it) == ring(id) - 1 } ?: me }
    val children = hops.keys.sorted().groupBy { parent.getValue(it) }

    fun leaves(id: String): Int = children[id]?.sumOf(::leaves) ?: 1
    val nodes = ArrayList<NetworkMap.Node>()
    val paths = mutableMapOf<String, List<String>>()
    fun spread(id: String, from: Double, to: Double) {
        var at = from
        val total = leaves(id)
        val path = if (id == me) listOf(me) else paths[id]
        for (c in children[id].orEmpty()) {
            val width = (to - from) * leaves(c) / total
            nodes += NetworkMap.Node(c, ring(c), at + width / 2)
            // A missing parent is drawn as a root, but isn't a known Bluetooth link.
            if (path != null && id in near[c].orEmpty()) paths[c] = path + c
            spread(c, at, at + width)
            at += width
        }
    }
    // A lone branch sits diagonally so its links run clear of the names.
    val middle = if (children[me]?.size == 1) -PI / 4 else PI / 2
    spread(me, middle - PI, middle + PI)
    return NetworkMap(nodes, lines, paths)
}
