//
//  CountedView.swift
//  UIKitCounterApp
//
//  The app's one name for UIView's animation methods. In Debug it is HeadlessKitUIKit's counted
//  copy, which the settle after a headless action waits for; in Release it is UIView itself, so
//  every call site is the plain UIView call and nothing of the kit is built.
//

import UIKit
#if DEBUG
import HeadlessKitUIKit
typealias CountedView = HeadlessUIView
#else
typealias CountedView = UIView
#endif
