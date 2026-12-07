# Embedded desktop toolbox

Upstream is momenbasel/PureMac v3.4.0, commit 944b7a6d27f2fc74c8afd9c5e082b3a5145f0668. The upstream application source, Xcode project, unit tests, UI tests, README and MIT license are included. The separately distributed Go CLI is outside this desktop build.

Starting with Luma 0.4.1, Swift Package Manager compiles the desktop views and engines as PureMacKit and links them into Luma. Luma owns the main window, menu-bar item, navigation, Finder service and URL handler. The toolbox exposes 24 allowlisted routes with shared scan models. File operations use the upstream review screens and confirmation flows. Luma imports exclusion lists and explicitly enabled scheduling preferences from its former bundled helper on first launch.

The standalone PureMac Xcode target is also retained. The packaged Luma app includes the upstream MIT license and localization tables in its resources.
