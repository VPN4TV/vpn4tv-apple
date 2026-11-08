import Foundation
import SwiftUI

public func FormView(@ViewBuilder content: () -> some View) -> some View {
    Form {
        content()
    }
    #if os(macOS)
    .formStyle(.grouped)
    #endif
}

public func FormTextItem(_ name: LocalizedStringKey, _ value: String) -> some View {
    #if os(tvOS)
        Button {} label: {
            HStack {
                Text(name)
                Spacer()
                Text(value)
                    .multilineTextAlignment(.trailing)
                    // VPN4TV: as the TV's other values (Вкл., Как в системе):
                    // secondary, not a monospaced caption.
                    .foregroundStyle(.secondary)
            }
        }
    #else
        HStack(alignment: .firstTextBaseline) {
            Text(name)
            Text(value)
                .multilineTextAlignment(.trailing)
                // VPN4TV: in the row's own font and the secondary colour, as
                // the values in the root of Settings and on the TV (HIG,
                // typography: few typefaces): a small monospaced caption stood
                // next to regular values, the same version in two fonts.
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    #endif
}

public func FormTextItem(_ name: LocalizedStringKey, _ systemImage: String, @ViewBuilder _ value: () -> some View) -> some View {
    #if os(tvOS)
        Button {} label: {
            HStack {
                Label(name, systemImage: systemImage)
                Spacer()
                value()
                    .multilineTextAlignment(.trailing)
                    // VPN4TV: as the TV's other values (Вкл., Как в системе):
                    // secondary, not a monospaced caption.
                    .foregroundStyle(.secondary)
            }
        }
    #else
        HStack {
            Label(name, systemImage: systemImage)
            Spacer()
            value()
                .multilineTextAlignment(.trailing)
                // VPN4TV: the row's font, secondary (see above).
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    #endif
}

public func FormItem(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    #if os(iOS)
        HStack {
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer()
            Spacer()
            content()
        }
    #elseif os(tvOS)
        HStack {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer()
            Spacer()
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .layoutPriority(1)
        }
    #elseif os(macOS)
        LabeledContent(title) {
            content()
                .labelsHidden()
        }
    #endif
}

public func FormToggle(_ titleKey: LocalizedStringKey, _ subtitleKey: LocalizedStringKey, _ isOn: Binding<Bool>, header: LocalizedStringKey? = nil, _ action: @escaping (_ newValue: Bool) async -> Void) -> some View {
    #if os(macOS)
        Section {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading) {
                    Text(titleKey)
                    Spacer()
                    Text(subtitleKey)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .onChangeCompat(of: isOn.wrappedValue) { newValue in
                Task {
                    await action(newValue)
                }
            }
        } header: {
            if let header {
                Text(header)
            }
        }
    #else
        Section {
            Toggle(titleKey, isOn: isOn)
                .onChangeCompat(of: isOn.wrappedValue) { newValue in
                    Task {
                        await action(newValue)
                    }
                }
        } header: {
            if let header {
                Text(header)
            }
        } footer: {
            Text(subtitleKey)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    #endif
}

public func FormButton(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
    Button(action: action, label: label)
    #if os(macOS)
        .buttonStyle(.plain)
        .foregroundColor(.accentColor)
    #endif
}

public func FormButton(_ titleKey: some StringProtocol, action: @escaping () -> Void) -> some View {
    Button(titleKey, action: action)
    #if os(macOS)
        .buttonStyle(.plain)
        .foregroundColor(.accentColor)
    #endif
}

public func FormButton(role: ButtonRole?, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
    Button(role: role, action: action, label: label)
    #if os(macOS)
        .buttonStyle(.plain)
        .foregroundColor(.accentColor)
    #endif
}

public func FormNavigationLink(@ViewBuilder destination: () -> some View, @ViewBuilder label: () -> some View) -> some View {
    #if !os(tvOS)
        return NavigationLink(destination: destination, label: label)
    #else
        return NavigationLink(destination: {
            destination()
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        BackButton()
                    }
                }
        }, label: label)
    #endif
}

#if os(macOS)
    public func FormNavigationLink(value: some Hashable, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(value: value, label: label)
    }

    public extension View {
        func formNavigationDestination<D: Hashable>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> some View) -> some View {
            navigationDestination(for: data, destination: destination)
        }
    }
#endif
