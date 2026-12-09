//
//  SearchContentView.swift
//  Aidoku
//
//  Created by Skitty on 11/14/25.
//

import AidokuRunner
import SwiftUI

struct SearchContentView: View {
    @StateObject private var viewModel: ViewModel
    @Binding private var searchText: String
    @Binding var searchCommitToggle: Bool
    @Binding private var filters: [FilterValue]
    let openResult: (ViewModel.SearchResult) -> Void
    let dismissKeyboard: () -> Void
    let path: NavigationCoordinator

    @State private var keyboardOffset: CGFloat = 0
    @State private var showFailedSources = false
    @Namespace private var animation

    init(
        viewModel: ViewModel,
        searchText: Binding<String>,
        searchCommitToggle: Binding<Bool> = .constant(false),
        filters: Binding<[FilterValue]>,
        openResult: @escaping (ViewModel.SearchResult) -> Void,
        dismissKeyboard: @escaping () -> Void,
        path: NavigationCoordinator
    ) {
        self._viewModel = StateObject(wrappedValue: viewModel)
        self._searchText = searchText
        self._searchCommitToggle = searchCommitToggle
        self._filters = filters
        self.openResult = openResult
        self.dismissKeyboard = dismissKeyboard
        self.path = path
    }

    var body: some View {
        Group {
            if searchText.isEmpty && viewModel.history.isEmpty {
                UnavailableView(
                    NSLocalizedString("NO_RECENT_SEARCHES"),
                    systemImage: "magnifyingglass",
                    description: Text(NSLocalizedString("NO_RECENT_SEARCHES_TEXT"))
                )
                .offset(y: -keyboardOffset / 2)
                .ignoresSafeArea(.all)
            } else if !searchText.isEmpty && viewModel.resultsIsEmpty && viewModel.failedSources.isEmpty {
                if viewModel.isLoading {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .ignoresSafeArea()
                } else {
                    UnavailableView.search(text: searchText)
                        .ignoresSafeArea()
                }
            } else {
                List {
                    if searchText.isEmpty {
                        if !viewModel.history.isEmpty {
                            historyItems
                        }
                    } else {
                        searchResults
                        if !viewModel.failedSources.isEmpty {
                            failedSourcesSection
                        }
                    }
                }
                .scrollBackgroundHiddenPlease()
                .scrollDismissesKeyboardImmediately()
                .listStyle(.grouped)
                .environment(\.defaultMinListRowHeight, 10)
            }
        }
        .detectKeyboardOffset($keyboardOffset)
        .animation(.default, value: viewModel.results)
        .navigationTitle(NSLocalizedString("SEARCH"))
        .onChange(of: searchText) { newValue in
            if newValue.isEmpty {
                viewModel.results = []
                viewModel.failedSources = []
                showFailedSources = false
            }
            viewModel.search(query: newValue, delay: true)
        }
        .onChange(of: searchCommitToggle) { _ in
            viewModel.search(query: searchText, delay: false)
        }
        .onChange(of: filters) { newValue in
            viewModel.updateFilters(newValue)
        }
    }

    var historyItems: some View {
        Section {
            ForEach(viewModel.history.reversed(), id: \.self) { item in
                VStack(spacing: 0) {
                    Button {
                        searchText = item
                        dismissKeyboard()
                        viewModel.search(query: item, delay: false)
                    } label: {
                        HStack {
                            let imageName = if #available(iOS 18.0, *) {
                                "clock.arrow.trianglehead.counterclockwise.rotate.90"
                            } else {
                                "clock.arrow.circlepath"
                            }
                            Image(systemName: imageName)
                                .foregroundStyle(.tint)
                                .imageScale(.small)
                            Text(item)
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(ListButtonStyle(tint: false))

                    Divider().padding(.horizontal)
                }
                .swipeActions {
                    Button(role: .destructive) {
                        viewModel.removeHistory(item: item)
                    } label: {
                        Label(NSLocalizedString("DELETE"), systemImage: "trash")
                    }
                }
                .foregroundStyle(.primary)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(.zero)
            }
        } header: {
            HStack {
                Text(NSLocalizedString("RECENTLY_SEARCHED"))
                Spacer()
                Button(NSLocalizedString("CLEAR")) {
                    viewModel.clearHistory()
                }
            }
            .font(.body)
            .textCase(nil)
        }
    }

    var searchResults: some View {
        ForEach(viewModel.results) { searchResult in
            let source = searchResult.source
            let result = searchResult.result
            let id = {
                var hasher = Hasher()
                for entry in result.entries {
                    hasher.combine(entry)
                }
                return hasher.finalize()
            }()
            if !result.entries.isEmpty {
                Section {
                    HomeScrollerView(
                        source: source,
                        component: .init(
                            title: nil,
                            value: .scroller(entries: result.entries.map { $0.intoLink() })
                        )
                    )
                    .id("\(source.key).\(id)") // fixes issue with incorrect entries showing
                    .environmentObject(path)
                    .listRowBackground(Color.clear)
                    .listRowInsets(.zero)
                    .listRowSeparator(.hidden)
                } header: {
                    HStack {
                        SourceIconView(
                            sourceId: source.key,
                            imageUrl: source.imageUrl,
                            iconSize: 29
                        )
                        .scaleEffect(0.75)
                        Text(source.name)

                        Spacer()

                        let isPinned = viewModel.isSourcePinned(source.key)
                        Button {
                            viewModel.togglePinSource(source.key)
                        } label: {
                            Image(systemName: isPinned ? "pin.fill" : "pin")
                                .font(.subheadline)
                                .foregroundColor(isPinned ? .accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            NSLocalizedString(isPinned ? "UNPIN_SOURCE" : "PIN_SOURCE")
                        )

                        Button(NSLocalizedString("VIEW_MORE")) {
                            openResult(searchResult)
                        }
                    }
                    .font(.body)
                    .textCase(nil)
                }
            }
        }
    }

    var failedSourcesSection: some View {
        Section {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { showFailedSources || (viewModel.resultsIsEmpty && !viewModel.isLoading) },
                    set: { showFailedSources = $0 }
                )
            ) {
                ForEach(viewModel.failedSources) { entry in
                    let isRetrying = viewModel.retryingSourceKeys.contains(entry.source.key)
                    HStack(spacing: 10) {
                        SourceIconView(
                            sourceId: entry.source.key,
                            imageUrl: entry.source.imageUrl,
                            iconSize: 24
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.source.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(
                                entry.reason == .timeout
                                    ? NSLocalizedString("SEARCH_SOURCE_TIMEOUT")
                                    : NSLocalizedString("SEARCH_SOURCE_FAILED")
                            )
                            .font(.caption)
                            .foregroundColor(entry.reason == .timeout ? .orange : .red)
                        }

                        Spacer()

                        Button {
                            viewModel.retrySource(entry.source)
                        } label: {
                            if isRetrying {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(NSLocalizedString("RETRY"))
                                    .font(.caption.weight(.medium))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRetrying)
                    }
                    .padding(.vertical, 2)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(
                        String(
                            format: NSLocalizedString("SEARCH_FAILED_SOURCES_FORMAT"),
                            viewModel.failedSources.count
                        )
                    )
                    .font(.subheadline.weight(.medium))

                    Spacer()

                    Button(NSLocalizedString("SEARCH_RETRY_ALL")) {
                        viewModel.retryAllFailedSources()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(!viewModel.retryingSourceKeys.isEmpty)
                }
            }
        }
    }
}
