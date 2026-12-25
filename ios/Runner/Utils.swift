//
//  Utils.swift
//  Runner
//
//  Created by lolli on 2023/9/16.
//

import Foundation

/// The main bundle and its status extension share a container.
let appGroupId: String = {
    let bundle = Bundle.main.bundleIdentifier ?? "com.lollipopkit.toolbox"
    let suffix = ".StatusWidget"
    let root = bundle.hasSuffix(suffix) ? String(bundle.dropLast(suffix.count)) : bundle
    return "group." + root
}()

let helpUrl = URL(string: "https://serverbox.lollipopkit.com/docs/advanced/widgets/")!

extension Date {
    func toStr() -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = Locale.current
        return formatter.string(from: self)
    }
}

