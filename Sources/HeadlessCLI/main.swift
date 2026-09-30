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

let arguments = Array(CommandLine.arguments.dropFirst())
do {
	// `help` works anywhere: a missing or unusable headless.json fails every other command.
	try await HeadlessTool.run(arguments, project: try HeadlessProjectFile.load())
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
