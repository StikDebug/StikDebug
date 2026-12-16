//
//  IconsFetcher.swift
//  Dont change the name of the actual file (it will break stuff)
//  StikDebug
//
//  Created by neoarz on 3/28/25.
//

import UIKit

class AppStoreIconFetcher {
    private static let queue = DispatchQueue(label: "com.stik.stikdebug.iconFetchQueue", attributes: .concurrent)

    static func getIcon(
        for bundleID: String, configuration: DeviceConnectionContext.Configuration,
        completion: @escaping (UIImage?) -> Void
    ) {
        queue.async {
            let icon = try? JITEnableContext.shared.getAppIcon(withBundleId: bundleID, configuration: configuration)
            DispatchQueue.main.async {
                completion(DeviceConnectionContext.Configuration() == configuration ? icon : nil)
            }
        }
    }
}
