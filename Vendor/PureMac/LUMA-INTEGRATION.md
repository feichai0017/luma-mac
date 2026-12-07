# Embedded desktop toolbox

Upstream is momenbasel/PureMac v3.4.0, commit 944b7a6d27f2fc74c8afd9c5e082b3a5145f0668. The upstream application source, Xcode project, unit tests, UI tests, README and MIT license are included. The separately distributed Go CLI is outside this desktop build.

Luma builds the desktop target locally under the bundle identifier org.lumaworkbench.DailyMac.Tools. It is nested in Luma.app/Contents/Helpers. The Luma tool catalog opens a fixed set of view destinations through an application-targeted URL or launch argument. The integration also gives the scheduler its own label, protects the host and helper from its app uninstaller, and includes a no-scan probe for verifying that the Duplicate Finder view appears. Source and credit remain available in the toolbox, and the license is also included in the host application's resources. No copy of the user's installed PureMac is needed.
