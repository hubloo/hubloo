import Kit

/// ProtoView builds the nodes of the declarative view language as the service sends them, for the
/// previews and the tests.
enum ProtoView {
    static func node(_ component: Hubloo_V1_View.OneOf_Component, version: Int32 = 1) -> Hubloo_V1_View {
        var view = Hubloo_V1_View()
        view.componentVersion = version
        view.component = component
        return view
    }

    static func section(
        _ title: String, trailing: String = "", link: String = "", _ children: [Hubloo_V1_View]
    ) -> Hubloo_V1_View {
        var section = Hubloo_V1_Section()
        section.title = title
        section.trailingText = trailing
        section.link = link
        section.children = children
        return node(.section(section))
    }

    static func row(_ configure: (inout Hubloo_V1_Row) -> Void) -> Hubloo_V1_View {
        var row = Hubloo_V1_Row()
        configure(&row)
        return node(.row(row))
    }

    static func progressRow(
        _ label: String, _ fraction: Double, value: String = "", tone: Hubloo_V1_Tone = .unspecified
    )
        -> Hubloo_V1_View
    {
        var row = Hubloo_V1_ProgressRow()
        row.label = label
        row.fraction = fraction
        row.valueText = value
        row.tone = tone
        return node(.progressRow(row))
    }

    static func list(visible: Int32, more: String = "", _ children: [Hubloo_V1_View]) -> Hubloo_V1_View {
        var list = Hubloo_V1_CollapsibleList()
        list.visibleCount = visible
        list.moreLabel = more
        list.children = children
        return node(.collapsibleList(list))
    }

    static func status(_ kind: Hubloo_V1_StatusKind) -> Hubloo_V1_View {
        var icon = Hubloo_V1_StatusIcon()
        icon.kind = kind
        return node(.statusIcon(icon))
    }

    static func diffStats(_ added: Int32, _ removed: Int32) -> Hubloo_V1_View {
        node(.diffStats(diff(added, removed)))
    }

    static func diff(_ added: Int32, _ removed: Int32) -> Hubloo_V1_DiffStats {
        var stats = Hubloo_V1_DiffStats()
        stats.added = added
        stats.removed = removed
        return stats
    }

    static func tile(_ label: String, _ value: String, unit: String = "", fraction: Double? = nil) -> Hubloo_V1_View {
        var tile = Hubloo_V1_Tile()
        tile.label = label
        tile.value = value
        tile.unit = unit
        if let fraction { tile.fraction = fraction }
        return node(.tile(tile))
    }

    static func link(_ url: String, label: String = "") -> Hubloo_V1_View {
        var link = Hubloo_V1_ExternalLink()
        link.url = url
        link.label = label
        return node(.externalLink(link))
    }

    static func button(
        _ actionID: String, _ label: String, style: Hubloo_V1_ActionButtonStyle = .unspecified, disabled: Bool = false,
        confirm: String = ""
    ) -> Hubloo_V1_View {
        var button = Hubloo_V1_ActionButton()
        button.actionID = actionID
        button.label = label
        button.style = style
        button.disabled = disabled
        button.confirm = confirm
        return node(.actionButton(button))
    }

    static func stack(_ children: [Hubloo_V1_View]) -> Hubloo_V1_View {
        var stack = Hubloo_V1_Stack()
        stack.children = children
        return node(.stack(stack))
    }

    static func hStack(divided: Bool = false, _ children: [Hubloo_V1_View]) -> Hubloo_V1_View {
        var stack = Hubloo_V1_HStack()
        stack.children = children
        stack.divided = divided
        return node(.hStack(stack))
    }

    static func state(_ moduleID: String, order: Int32, version: Int64 = 1, _ view: Hubloo_V1_View?)
        -> Hubloo_V1_ModuleState
    {
        var state = Hubloo_V1_ModuleState()
        state.moduleID = moduleID
        state.sessionID = "ses_preview"
        state.version = version
        state.order = order
        if let view { state.view = view }
        return state
    }
}

/// ModuleSamples are the states of the built-in modules of a busy session, for the previews.
enum ModuleSamples {
    static let states: [Hubloo_V1_ModuleState] = [
        ProtoView.state(
            "context", order: 10,
            ProtoView.progressRow("Context", 0.42)),
        ProtoView.state(
            "limits", order: 20,
            ProtoView.section(
                "Limits", trailing: "resets Mon 9 AM",
                [
                    ProtoView.progressRow("Week", 0.38), ProtoView.progressRow("Fable", 0.93, tone: .warning),
                    ProtoView.progressRow("Sonnet", 0.12),
                ])),
        ProtoView.state(
            "machine", order: 25,
            ProtoView.section(
                "Machine",
                [
                    ProtoView.row {
                        $0.symbol = "laptopcomputer"
                        $0.text = "MacBook Pro"
                    }
                ])),
        ProtoView.state(
            "agents", order: 30,
            ProtoView.section(
                "Agents",
                [
                    ProtoView.row {
                        $0.status = .running
                        $0.text = "Security"
                        $0.trailingValue = "1 min"
                    },
                    ProtoView.row {
                        $0.status = .succeeded
                        $0.text = "Doc"
                    },
                ])),
        ProtoView.state(
            "background", order: 35,
            ProtoView.section(
                "Background",
                [
                    ProtoView.row {
                        $0.status = .running
                        $0.text = "pnpm dev --port 3000"
                        $0.mono = true
                        $0.trailingValue = "4 min"
                    },
                    ProtoView.row {
                        $0.status = .failed
                        $0.text = "go test ./internal/..."
                        $0.mono = true
                        $0.tooltip = "go test ./internal/...\n  -run TestLogin"
                        $0.trailingValue = "2 min"
                    },
                ])),
        ProtoView.state(
            "tasks", order: 40,
            ProtoView.section(
                "Tasks",
                [
                    ProtoView.row {
                        $0.status = .taskDone
                        $0.text = "Read the current auth"
                        $0.muted = true
                    },
                    ProtoView.row {
                        $0.status = .taskActive
                        $0.text = "Run the tests"
                    },
                    ProtoView.row {
                        $0.status = .taskPending
                        $0.text = "Clean up the routes"
                    },
                ])),
        ProtoView.state(
            "git", order: 50,
            ProtoView.section(
                "Git",
                [
                    ProtoView.row {
                        $0.symbol = "arrow.triangle.branch"
                        $0.text = "feat/auth-middleware"
                        $0.mono = true
                        $0.trailingValue = "↑3"
                    },
                    ProtoView.row {
                        $0.symbol = "folder.badge.gearshape"
                        $0.text = "auth"
                        $0.mono = true
                        $0.trailingDiff = ProtoView.diff(48, 24)
                    },
                    ProtoView.row {
                        $0.symbol = "arrow.triangle.pull"
                        $0.symbolTone = .success
                        $0.text = "Auth as middleware"
                        $0.trailingValue = "#142"
                        $0.link = "https://github.com/hubloo/api/pull/142"
                    },
                    ProtoView.hStack([
                        ProtoView.button("push", "Push", style: .primary, disabled: true),
                        ProtoView.button(
                            "discard", "Delete", style: .destructive, confirm: "Delete the worktree?"),
                    ]),
                ])),
        ProtoView.state(
            "ci", order: 60,
            ProtoView.section(
                "GitHub Actions", link: "https://github.com/hubloo/api/actions",
                [
                    ProtoView.row {
                        $0.status = .failed
                        $0.text = "e2e"
                        $0.trailingValue = "2 min"
                    },
                    ProtoView.row {
                        $0.status = .running
                        $0.text = "build"
                        $0.trailingValue = "1 min"
                    },
                    ProtoView.row {
                        $0.status = .succeeded
                        $0.text = "6 checks passed"
                    },
                    ProtoView.link("https://github.com/hubloo/api/actions", label: "All runs"),
                ])),
        ProtoView.state(
            "commits", order: 70,
            ProtoView.section(
                "Commits",
                [
                    ProtoView.list(
                        visible: 3, more: "2 more",
                        (1...5).map { index in
                            ProtoView.row {
                                $0.code = "a1b2c3\(index)"
                                $0.text = "Commit \(index)"
                                $0.trailingValue = "\(index)h"
                            }
                        })
                ])),
        // A module this app cannot draw, and one with nothing to show: neither has a block.
        ProtoView.state(
            "future", order: 5, ProtoView.section("Later", [ProtoView.tile("Cost", "1", unit: "$")]).withVersion(2)),
        ProtoView.state("empty", order: 15, nil),
    ]
}

extension Hubloo_V1_View {
    /// The view, needing the given version of the catalogue.
    func withVersion(_ version: Int32) -> Hubloo_V1_View {
        var view = self
        view.componentVersion = version
        return view
    }
}
