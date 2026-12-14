//
//  Item.swift
//  volley
//
//  Created by 陈景峰 on 2026/12/14.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
