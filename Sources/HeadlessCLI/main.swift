//
//  main.swift
//  HeadlessCLI
//

// The one source file with a branch outside the gate: a release build without the HeadlessHost
// trait still links this executable, and it must say why it does nothing rather than exit quietly.
#if DEBUG || HeadlessHost
#if os(macOS)

import Foundation
import HeadlessKit
import HeadlessSimulatorLauncher

/// `headless.json` from the working directory, read up front but required only by a command that
/// uses it: `help` works anywhere. Every command validates the working directory first, so a
/// missing or unusable file is reported there, before anything below is read. It forwards every
/// requirement `HeadlessProjectFile` implements itself; the rest are the protocol's defaults for both.
struct ProjectFileInWorkingDirectory: HeadlessProject {

	let loaded: Result<HeadlessProjectFile, any Error>

	private var file: HeadlessProjectFile? { try? loaded.get() }

	var app: URL { file?.app ?? URL(fileURLWithPath: HeadlessProjectFile.fileName) }
	var bundleIdentifier: String { get throws { try loaded.get().bundleIdentifier } }
	var devicePrefix: String { file?.devicePrefix ?? "headless-" }
	var scenariosDirectory: URL { file?.scenariosDirectory ?? URL(fileURLWithPath: "HeadlessScenarios") }
	var navigationMap: URL? { file?.navigationMap }

	func validateWorkingDirectory() throws {
		try loaded.get().validateWorkingDirectory()
	}

	func build(destination: () async throws -> String) async throws {
		try await loaded.get().build(destination: destination)
	}
}

let arguments = Array(CommandLine.arguments.dropFirst())
let project = ProjectFileInWorkingDirectory(loaded: Result { try HeadlessProjectFile.load() })
do {
	try await HeadlessTool.run(arguments, project: project)
} catch {
	if let message = HeadlessTool.message(for: error) {
		FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
	}
	exit(HeadlessTool.exitCode(for: error))
}

#endif
#else

import Foundation

FileHandle.standardError.write(Data("headless: build with --traits HeadlessHost (or in debug); release builds without the trait contain no kit code\n".utf8))
exit(1)

#endif
