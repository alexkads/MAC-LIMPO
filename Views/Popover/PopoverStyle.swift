// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

/// A aparência do popover num tema. Todas as telas têm a mesma estrutura; só
/// estes valores mudam. No Liquid Glass são cores semânticas e o vidro nativo
/// (controles em `.glass`/`.glassProminent`, conteúdo em preenchimento
/// semântico, sem vidro sobre vidro).
struct PopoverStyle {
    let theme: AppTheme
    let colorScheme: ColorScheme

    var palette: ThemePalette { theme.palette }
    var isGlass: Bool { palette.isGlass }
    var isNeon: Bool { palette.surfaceStyle == .neon }

    // MARK: Cores

    var text: Color { palette.primaryText }
    var secondary: Color { palette.secondaryText }
    var tertiary: Color {
        switch theme {
        case .cyberpunk: Color(hex: "5FD3DD")
        case .matrix: Color(hex: "4CC987")
        default: Color(nsColor: .tertiaryLabelColor)
        }
    }

    var accent: Color {
        switch theme {
        case .liquidGlass: .accentColor
        case .classic: Color(hex: "7B6CF0")
        case .cyberpunk: Color(hex: "00F0FF")
        case .matrix: Color(hex: "00FF7F")
        }
    }

    /// O que dá para liberar, na barra do disco.
    var cleanable: Color {
        switch theme {
        case .cyberpunk: Color(hex: "FF2E97")
        case .matrix: Color(hex: "00FF7F")
        default: .orange
        }
    }

    var used: Color {
        switch theme {
        case .cyberpunk: Color(hex: "355266")
        case .matrix: Color(hex: "2E5B44")
        default: Color.secondary.opacity(0.55)
        }
    }

    var track: Color {
        switch theme {
        case .cyberpunk: Color(hex: "00F0FF").opacity(0.12)
        case .matrix: Color(hex: "00FF7F").opacity(0.12)
        default: Color.primary.opacity(0.08)
        }
    }

    var separator: Color {
        switch theme {
        case .cyberpunk: Color(hex: "00F0FF").opacity(0.16)
        case .matrix: Color(hex: "00FF7F").opacity(0.14)
        default: Color(nsColor: .separatorColor)
        }
    }

    var warning: Color {
        switch theme {
        case .cyberpunk: Color(hex: "FFD23F")
        case .matrix: Color(hex: "C6FF3D")
        default: .orange
        }
    }

    var danger: Color {
        switch theme {
        case .cyberpunk: Color(hex: "FF7DC0")
        case .matrix: Color(hex: "FF8A80")
        default: .red
        }
    }

    var success: Color {
        switch theme {
        case .cyberpunk: Color(hex: "00F0FF")
        case .matrix: Color(hex: "00FF7F")
        default: .green
        }
    }

    /// Texto sobre o botão principal.
    var onAccent: Color {
        switch theme {
        case .cyberpunk: Color(hex: "05070D")
        case .matrix: Color(hex: "021008")
        default: .white
        }
    }

    var primaryFill: AnyShapeStyle {
        switch theme {
        case .liquidGlass: AnyShapeStyle(Color.accentColor)
        case .classic: AnyShapeStyle(LinearGradient(colors: [Color(hex: "2F6FE0"), Color(hex: "7B4FE0")], startPoint: .leading, endPoint: .trailing))
        case .cyberpunk: AnyShapeStyle(LinearGradient(colors: [Color(hex: "00F0FF"), Color(hex: "FF2E97")], startPoint: .leading, endPoint: .trailing))
        case .matrix: AnyShapeStyle(Color(hex: "00FF7F"))
        }
    }

    var titleFill: AnyShapeStyle {
        isGlass ? AnyShapeStyle(text) : AnyShapeStyle(palette.accentGradient)
    }

    /// Texto legível sobre uma cor (pílulas do Clássico).
    static func readableText(on color: Color) -> Color {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance > 0.55 ? .black.opacity(0.85) : .white
    }

    /// Matrix tinge tudo de verde; os outros mantêm a cor de cada categoria.
    func color(of category: CleaningCategory) -> Color {
        palette.usesCategoryColors ? category.color : accent
    }

    // MARK: Formas

    var cornerRadius: CGFloat {
        switch theme {
        case .liquidGlass: 14
        case .classic: 14
        case .cyberpunk: 8
        case .matrix: 4
        }
    }

    var controlRadius: CGFloat {
        switch theme {
        case .liquidGlass: 999
        case .classic: 10
        case .cyberpunk: 6
        case .matrix: 3
        }
    }

    var tileRadius: CGFloat {
        switch theme {
        case .classic: 999
        case .cyberpunk: 6
        case .matrix: 3
        case .liquidGlass: 8
        }
    }

    var glowRadius: CGFloat { isNeon ? 8 : 0 }

    @ViewBuilder
    var background: some View {
        palette.backgroundView
    }
}

private struct PopoverStyleKey: EnvironmentKey {
    static let defaultValue = PopoverStyle(theme: .liquidGlass, colorScheme: .dark)
}

extension EnvironmentValues {
    var popoverStyle: PopoverStyle {
        get { self[PopoverStyleKey.self] }
        set { self[PopoverStyleKey.self] = newValue }
    }
}

// MARK: - Superfícies e botões

extension View {
    /// Cartão de conteúdo do popover.
    @ViewBuilder
    func popoverCard(_ style: PopoverStyle) -> some View {
        if style.theme == .classic, style.colorScheme == .dark {
            // controlBackgroundColor some no fundo escuro do popover.
            background(
                RoundedRectangle(cornerRadius: style.cornerRadius)
                    .fill(Color.white.opacity(0.07))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            )
        } else {
            themedSurface(style.palette, cornerRadius: style.cornerRadius)
        }
    }

    /// Botão principal da tela (Revisar e limpar, Limpar X GB, Concluir).
    @ViewBuilder
    func popoverPrimaryButton(_ style: PopoverStyle) -> some View {
        if style.isGlass {
            buttonStyle(.glassProminent).controlSize(.large)
        } else {
            buttonStyle(PopoverPrimaryButtonStyle(style: style))
        }
    }

    /// Botão secundário (Cancelar, Ocultar, Permitir, Tentar de novo).
    @ViewBuilder
    func popoverControlButton(_ style: PopoverStyle) -> some View {
        if style.isGlass {
            buttonStyle(.glass)
        } else {
            buttonStyle(PopoverControlButtonStyle(style: style))
        }
    }
}

struct PopoverPrimaryButtonStyle: ButtonStyle {
    let style: PopoverStyle
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(style.onAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(style.primaryFill, in: RoundedRectangle(cornerRadius: style.controlRadius == 999 ? 17 : style.controlRadius + 2))
            .shadow(color: style.isNeon ? style.accent.opacity(0.4) : .black.opacity(0.18), radius: style.isNeon ? 10 : 4, y: style.isNeon ? 0 : 2)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

struct PopoverControlButtonStyle: ButtonStyle {
    let style: PopoverStyle
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.controlRadius == 999 ? 13 : style.controlRadius)
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(style.isNeon ? style.accent : style.text)
            .padding(.horizontal, 10)
            .frame(minHeight: 26)
            .background(style.isNeon ? style.accent.opacity(0.08) : Color.primary.opacity(0.08), in: shape)
            .overlay(shape.strokeBorder(style.isNeon ? style.accent.opacity(0.5) : .clear, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(shape)
    }
}
