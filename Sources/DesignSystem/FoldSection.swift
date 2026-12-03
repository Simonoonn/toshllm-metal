// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A section that folds down to one line. The point is not decoration: the
/// generation tabs stack ten-odd rows, and what a run actually needs (model,
/// prompt, shape) gets lost among the ones that only change once.
///
/// The summary stays visible while folded, so the values a collapsed section
/// holds are never a mystery — that is the difference between hiding rows and
/// hiding the truth.
struct FoldSection<Content: View>: View {
    var title: String
    var systemImage: String
    /// One line of live values for the header: "864×480 · 22 frames · 0.9 s".
    var summary: String?
    @Binding var expanded: Bool
    /// Optional trailing control drawn before the chevron.
    var accessory: AnyView?
    /// Panels that already live on a card surface (image tab) keep it; on a bare
    /// stack (video sidebar) the fold is just a header plus its rows.
    var showsSurface = false
    @ViewBuilder var content: () -> Content

    init(_ title: String,
         systemImage: String,
         summary: String? = nil,
         expanded: Binding<Bool>,
         accessory: AnyView? = nil,
         showsSurface: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.summary = summary
        self._expanded = expanded
        self.accessory = accessory
        self.showsSurface = showsSurface
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(.horizontal, CardMetrics.padding)
                .padding(.bottom, CardMetrics.padding)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(showsSurface ? AnyView(RoundedRectangle(cornerRadius: CardMetrics.corner)
            .fill(WorkspaceStyle.surface)
            .overlay(RoundedRectangle(cornerRadius: CardMetrics.corner)
                .strokeBorder(WorkspaceStyle.border))) : AnyView(EmptyView()))
        .animation(.easeInOut(duration: 0.16), value: expanded)
    }

    private var header: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                Label(title, systemImage: systemImage)
                    .font(.headline)
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 8)
                if let summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(summary)
                }
                if let accessory {
                    accessory
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal, CardMetrics.padding)
            .padding(.vertical, 11)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(summary ?? ""))
    }
}
