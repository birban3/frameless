//
//  FramelessApp.swift
//  Frameless
//
//  Created by Giorgio on 26/09/26.
//

import SwiftUI
import UIKit

@main
struct FramelessApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Portrait only: camera frames and Position assume a portrait phone.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .portrait
    }
}
