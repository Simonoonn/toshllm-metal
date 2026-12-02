// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Lets an assistant message hand its text to the image tab without the message
/// view knowing about the pool or the window mode. The default does nothing, so
/// previews and tests render unchanged.
private struct SendToImageKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var sendToImage: (String) -> Void {
        get { self[SendToImageKey.self] }
        set { self[SendToImageKey.self] = newValue }
    }
}
