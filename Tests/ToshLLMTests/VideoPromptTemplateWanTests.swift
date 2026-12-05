// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// Wan's text encoder reads one description. Feeding it H3's
/// `integrated_multimodal_description` / `overall_soundscape` sections — which
/// is what a copied H3 prompt does — writes audio directions into a model that
/// has no audio track.
final class VideoPromptTemplateWanTests: XCTestCase {

    func testSkeletonAsksForTheSixThingsWanReads() {
        let text = VideoPromptTemplate.wan(duration: 2.5)
        for section in ["主体：", "动作：", "环境：", "镜头：", "光线：", "风格："] {
            XCTAssertTrue(text.contains(section), "missing \(section)")
        }
    }

    func testSkeletonNeverMentionsH3SectionsOrPictureTags() {
        for hasInit in [true, false] {
            let text = VideoPromptTemplate.wan(duration: 4, hasInit: hasInit)
            for section in ["integrated_multimodal_description", "overall_soundscape", "non_diegetic_music"] {
                XCTAssertFalse(text.contains(section), "\(section) is not part of a Wan prompt")
            }
            XCTAssertFalse(text.contains("<Picture"), "Wan has no reference-picture numbering")
        }
        let plain = VideoPromptTemplate.wan(duration: 2)
        XCTAssertTrue(plain.contains("不出声音"), "the skeleton has to say the model is silent")
    }

    func testFirstFrameVariantDoesNotAskToRedescribeTheSubject() {
        let withInit = VideoPromptTemplate.wan(duration: 2.5, hasInit: true)
        XCTAssertTrue(withInit.contains("首帧已给定"))
        XCTAssertFalse(withInit.contains("主体："), "the subject is already in the frame")
    }

    func testDurationIsTheRealClipLength() {
        XCTAssertTrue(VideoPromptTemplate.wan(duration: 1.75).contains("1.75 秒"))
        XCTAssertTrue(VideoPromptTemplate.wan(duration: 5).contains("5.00 秒"))
    }
}
