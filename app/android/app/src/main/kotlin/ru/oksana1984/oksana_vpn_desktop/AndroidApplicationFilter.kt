package ru.oksana1984.oksana_vpn_desktop

/** Missing packages are harmless in a denylist, but never weaken an allowlist. */
internal fun configureApplicationFilter(
    packages: List<String>,
    allowApps: Boolean,
    addApplication: (String) -> Boolean,
): Boolean {
    if (allowApps && packages.isEmpty()) return false

    for (packageId in packages) {
        val added = addApplication(packageId)
        if (allowApps && !added) return false
    }

    return true
}
