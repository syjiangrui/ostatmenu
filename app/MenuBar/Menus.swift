import AppKit
import MonitorCore

extension Controller {
    @discardableResult
    private func add(
        _ menu: NSMenu, _ title: String, _ selector: Selector? = nil, checked: Bool = false,
        value: Any? = nil, key: String = ""
    ) -> NSMenuItem {
        let row = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
        row.target = self
        row.representedObject = value
        row.state = checked ? .on : .off
        return row
    }
    func interfaces() -> NSMenu {
        let menu = NSMenu()
        add(menu, "自动汇总 · 有线与 Wi-Fi", #selector(selectInterface(_:)), checked: policy.scope == .automatic)
        menu.addItem(.separator())
        var names = latest.interfaces
        if case .named(let name) = policy.scope, !names.contains(name) { names.append(name) }
        for name in names {
            let title = wifi.contains(name) ? "Wi-Fi · \(name)" : name
            let suffix = latest.interfaces.contains(name) ? "" : " · 未连接"
            add(
                menu, title + suffix, #selector(selectInterface(_:)), checked: policy.scope == .named(name),
                value: name)
        }
        return menu
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        add(menu, policy.paused ? "继续监控" : "暂停监控", #selector(togglePause))
        let modes = NSMenu()
        modes.autoenablesItems = false
        for (option, name) in [(DisplayMode.network, "网速"), (.memory, "内存"), (.cpu, "CPU")] {
            let row = add(
                modes, name, #selector(toggleMetric(_:)), checked: mode.contains(option), value: option.rawValue
            )
            row.isEnabled = mode != option
        }
        if mode.contains(.memory) {
            modes.addItem(.separator())
            for style in MemoryStyle.allCases {
                add(
                    modes, style.label, #selector(selectMemoryStyle(_:)), checked: memoryStyle == style,
                    value: style.rawValue)
            }
        }
        if mode.contains(.cpu) {
            modes.addItem(.separator())
            if #available(macOS 14, *) {
                modes.addItem(.sectionHeader(title: "CPU 样式"))
            } else {
                add(modes, "CPU 样式").isEnabled = false
            }
            for style in CPUStyle.allCases {
                add(
                    modes, style.label, #selector(selectCPUStyle(_:)), checked: cpuStyle == style,
                    value: style.rawValue)
            }
        }
        add(menu, "菜单栏显示").submenu = modes
        add(menu, "网络接口").submenu = interfaces()
        let intervals = NSMenu()
        add(
            intervals, "自动 · 收起 3 秒，展开 1 秒", #selector(selectInterval(_:)), checked: policy.seconds == 0,
            value: 0)
        intervals.addItem(.separator())
        for s in [1, 2, 5] {
            add(intervals, "每 \(s) 秒", #selector(selectInterval(_:)), checked: policy.seconds == s, value: s)
        }
        if policy.conserve { add(intervals, "节能时最短为 2 秒").isEnabled = false }
        add(menu, "刷新间隔").submenu = intervals
        menu.addItem(.separator())
        add(menu, "退出 oStatMenu", #selector(quit), key: "q")
        return menu
    }
    @objc func togglePause() {
        policy.paused.toggle()
        applyPolicy()
    }
    @objc private func toggleMetric(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int else { return }
        mode.formSymmetricDifference(DisplayMode(rawValue: value))
        save()
        update()
    }
    @objc private func selectMemoryStyle(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int, let style = MemoryStyle(rawValue: value) else {
            return
        }
        memoryStyle = style
        save()
        update()
    }
    @objc private func selectCPUStyle(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int, let style = CPUStyle(rawValue: value) else {
            return
        }
        cpuStyle = style
        save()
        update()
    }
    @objc private func selectInterval(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Int else { return }
        policy.seconds = seconds
        save()
        applyPolicy()
    }
    @objc private func selectInterface(_ sender: NSMenuItem) {
        policy.scope = (sender.representedObject as? String).map(InterfaceScope.named) ?? .automatic
        save()
        applyPolicy()
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
