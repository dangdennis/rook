# Security policy

Report a vulnerability in private: open the repository's **Security** tab and
choose **Report a vulnerability**. Please don't open a public issue for it.

Include the version or commit, what an attacker can do, and the smallest app or
request that shows it.

Rook is before 1.0. Security fixes go to `main` and the next release of the
package or web platform; earlier releases are not patched. See [Releases and versions](docs/releases.md).

An app links the web platform into its binary, so a fix to the platform reaches
the app only after you update the platform URL and rebuild.
