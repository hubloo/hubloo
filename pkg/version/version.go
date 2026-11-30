// Package version holds the build metadata of the binaries, set at link time with -ldflags.
package version

// Version is the version of the build: a release tag, or the short commit of a development build.
var Version = "dev"

// Commit is the commit the binary was built from.
var Commit = "dev"
