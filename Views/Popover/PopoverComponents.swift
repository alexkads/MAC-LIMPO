// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

/// Peças comuns das telas do popover.
enum Bytes {
    static func text(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }
}

/// Texto traduzido com a concordância de número aplicada (`^[…](inflect: true)`).
/// `String(localized:)` não aplica a concordância; o `AttributedString` aplica.
func inflected(_ value: String.LocalizationValue) -> String {
    String(AttributedString(localized: value).characters)
}

/// Barra de cima das telas internas: voltar + título (+ ação à direita).
struct PopoverBackBar<Trailing: View>: View {
    let title: LocalizedStringKey
    let onBack: () -> Void
    @ViewBuilder var trailing: Trailing
    @Environment(\.popoverStyle) private var style

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .popoverControlButton(style)
            .keyboardShortcut(.cancelAction)
            .help("Back")
            .accessibilityLabel("Back")

            Text(title)
                .font(.system(size: 15, weight: .bold))
                .shadow(color: style.isNeon ? style.accent.opacity(0.5) : .clear, radius: style.glowRadius)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }
}

extension PopoverBackBar where Trailing == EmptyView {
    init(title: LocalizedStringKey, onBack: @escaping () -> Void) {
        self.init(title: title, onBack: onBack) { EmptyView() }
    }
}

/// Título de seção: "PODE LIMPAR · 7" + texto à direita.
struct PopoverSectionHeader: View {
    let title: String
    var trailing: String?
    var tint: Color?
    var icon: String?
    @Environment(\.popoverStyle) private var style

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            Text(title.uppercased(with: .current))
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(.system(size: 11, weight: .medium)).monospacedDigit()
            }
        }
        .foregroundStyle(tint ?? style.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 7)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Ícone da categoria num ladrilho com a cor dela.
struct CategoryTile: View {
    let category: CleaningCategory
    var size: CGFloat = 30
    @Environment(\.popoverStyle) private var style

    var body: some View {
        let color = style.color(of: category)
        let shape = RoundedRectangle(cornerRadius: style.tileRadius == 999 ? size / 2 : style.tileRadius)
        Image(systemName: category.icon)
            .font(.system(size: size * 0.47, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(style.theme == .classic ? .white : color)
            .frame(width: size, height: size)
            .background {
                if style.theme == .classic {
                    shape.fill(LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    shape.fill(color.opacity(style.isNeon ? 0.08 : 0.18))
                }
            }
            .overlay {
                if style.isNeon { shape.strokeBorder(color.opacity(0.6), lineWidth: 1) }
            }
            .shadow(color: style.isNeon ? color.opacity(0.35) : .clear, radius: 5)
            .accessibilityHidden(true)
    }
}

/// Tamanho de uma categoria: pílula colorida no Clássico, texto nos demais.
struct SizeLabel: View {
    let text: String
    var color: Color?
    @Environment(\.popoverStyle) private var style

    var body: some View {
        if style.theme == .classic, let color {
            Text(text)
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(PopoverStyle.readableText(on: color))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(color, in: Capsule())
                .lineLimit(1)
        } else {
            Text(text)
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .lineLimit(1)
        }
    }
}

/// Caixa de seleção do tema (a do sistema não se pinta nos temas neon).
struct PopoverCheckbox: View {
    let isOn: Bool
    var size: CGFloat = 20
    @Environment(\.popoverStyle) private var style

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3)
            .fill(isOn ? style.accent : .clear)
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.3)
                    .strokeBorder(isOn ? style.accent : style.secondary.opacity(0.7), lineWidth: 1.5)
            }
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.55, weight: .heavy))
                        .foregroundStyle(style.onAccent)
                }
            }
            .frame(width: size, height: size)
    }
}

/// Barra do disco: usado, o que dá para liberar (parte do usado) e livre.
struct DiskBar: View {
    let total: Int64
    let used: Int64
    let cleanable: Int64
    @Environment(\.popoverStyle) private var style

    var body: some View {
        let total = Double(max(1, total))
        let cleanable = Double(min(max(0, cleanable), max(0, used)))
        let usedOnly = Double(max(0, used)) - cleanable
        VStack(spacing: 7) {
            // Na GPU: os segmentos crescem até o valor e um brilho passa sobre o
            // que dá para liberar (`MetalBar`).
            MetalBar(configuration: MetalBarConfiguration(
                segments: [
                    .init(fraction: usedOnly / total, color: style.used),
                    .init(fraction: cleanable > 0 ? max(0.008, cleanable / total) : 0, color: style.cleanable)
                ],
                track: style.track,
                cornerRadius: 5,
                gap: 2,
                sheenSegment: 1,
                glow: style.isNeon ? 1 : 0
            ))
            .frame(height: 10)
            HStack {
                legend(style.used, String(localized: "Used \(Bytes.text(Int64(usedOnly + cleanable)))"))
                Spacer()
                legend(style.cleanable, String(localized: "Can free"))
                Spacer()
                legend(style.track, String(localized: "Free \(Bytes.text(Int64(total) - Int64(usedOnly + cleanable)))"), outlined: true)
            }
            .font(.system(size: 11))
            .foregroundStyle(style.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Disk: \(Bytes.text(Int64(usedOnly + cleanable))) used, \(Bytes.text(Int64(cleanable))) can be freed, \(Bytes.text(Int64(total) - Int64(usedOnly + cleanable))) free"))
    }

    private func legend(_ color: Color, _ text: String, outlined: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
                .overlay { if outlined { RoundedRectangle(cornerRadius: 2).strokeBorder(style.tertiary, lineWidth: 1) } }
            Text(text).lineLimit(1)
        }
    }
}

/// Barra de progresso do tema, na GPU. `flowing` liga o efeito "limpando"
/// (listras que correm e faíscas); `value == nil` é indeterminado.
struct PopoverProgressBar: View {
    var value: Double?
    var flowing = false
    var height: CGFloat = 6
    @Environment(\.popoverStyle) private var style

    var body: some View {
        MetalBar(configuration: MetalBarConfiguration(
            segments: [.init(fraction: min(1, max(0, value ?? 0)), color: style.accent)],
            track: style.track,
            cornerRadius: height / 2,
            flowing: flowing,
            indeterminate: value == nil,
            glow: style.isNeon ? 0.8 : 0
        ))
        .frame(height: height)
    }
}

/// Texto com o trecho buscado destacado.
func highlighted(_ text: String, _ query: String, color: Color) -> AttributedString {
    var attributed = AttributedString(text)
    guard !query.isEmpty, let range = attributed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
        return attributed
    }
    attributed[range].backgroundColor = color
    return attributed
}

/// Campo de busca. No Liquid Glass é o NSSearchField do sistema; nos outros,
/// um campo com a superfície do tema.
struct PopoverSearchField: View {
    @Binding var text: String
    @Environment(\.popoverStyle) private var style
    @FocusState private var focused: Bool

    var body: some View {
        if style.isGlass {
            NativeSearchField(text: $text, prompt: "Search categories or folders")
                .frame(height: 30)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(style.tertiary)
                TextField("Search categories or folders", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(style.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .popoverCard(style)
            .overlay {
                RoundedRectangle(cornerRadius: style.cornerRadius)
                    .strokeBorder(focused ? style.accent : .clear, lineWidth: 2)
            }
        }
    }
}

/// O NSSearchField do AppKit (lupa, botão de limpar, foco e acessibilidade do
/// sistema). O `.searchable` do SwiftUI precisa de uma barra de navegação, que
/// o popover não tem.
struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: LocalizedStringResource

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: prompt)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.controlSize = .large
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// Aviso colorido (Lixo, erro, Docker completo).
struct PopoverCallout<Content: View>: View {
    let icon: String
    let tint: Color
    @ViewBuilder var content: Content
    @Environment(\.popoverStyle) private var style

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(tint.opacity(style.isNeon ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: style.cornerRadius))
        .overlay {
            if style.isNeon {
                RoundedRectangle(cornerRadius: style.cornerRadius).strokeBorder(tint.opacity(0.4), lineWidth: 1)
            }
        }
    }
}

/// Spinner pequeno na cor do tema.
struct PopoverSpinner: View {
    var body: some View {
        ProgressView().controlSize(.small)
    }
}
