import ComposableArchitecture
import Extensions
import SwiftUI

@available(macOS 14.0, *)
public struct AntigravityUsageView: View {
    @Bindable private var store: StoreOf<AntigravityUsageReducer>
    private let managesScrolling: Bool
    public init(store: StoreOf<AntigravityUsageReducer>, managesScrolling: Bool = true) { self.store = store; self.managesScrolling = managesScrolling }
    public var body: some View {
        Group {
            if managesScrolling { ScrollView { content } } else { content }
        }
        .task { await store.send(.task).finish() }
        .onDisappear { store.send(.cancel) }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Image("antigravity", bundle: .module)
                    .resizable().scaledToFit().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Antigravity Usage".localized()).font(.title2.weight(.semibold))
                    if let plan = store.snapshot?.plan {
                        Text(plan).font(.headline).accessibilityLabel("Current plan: %@".localizeWithFormat(arguments: plan))
                    } else {
                        Text("Uses your local agy CLI session".localized()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Refresh".localized(), systemImage: "arrow.clockwise") { store.send(.refreshTapped) }.disabled(store.isRefreshing)
            }
            if let failure = store.failure {
                errorBanner(failure)
            }
            if let snapshot = store.snapshot {
                if store.isStale { Label("Showing the last successful update".localized(), systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let description = snapshot.description {
                    Text(description).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(snapshot.groups) { group in groupCard(group) }
                if snapshot.groups.allSatisfy(\.buckets.isEmpty) {
                    Text("No usage limits were reported for this account.".localized()).foregroundStyle(.secondary)
                }
                Text("Updated %@".localizeWithFormat(arguments: snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.footnote).foregroundStyle(.secondary)
            } else if store.isRefreshing {
                ProgressView("Loading Antigravity usage".localized()).frame(maxWidth: .infinity, minHeight: 180)
            } else if store.failure != nil {
                ContentUnavailableView("Antigravity usage unavailable".localized(), systemImage: "chart.bar.xaxis")
            }
        }.padding(24)
    }
    private func groupCard(_ group: AntigravityUsageGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(group.name).font(.headline)
            if let description = group.description {
                Text(description).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(group.buckets) { bucket in
                bucketCard(bucket)
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
    private func bucketCard(_ bucket: AntigravityUsageBucket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("%@: %@%% left".localizeWithFormat(arguments: bucket.name, bucket.quota.remainingPercent.formatted())).font(.subheadline.weight(.medium))
            ProgressView(value: Double(bucket.quota.remainingPercent), total: 100)
                .tint(bucket.quota.remainingPercent < 20 ? .red : .orange)
                .accessibilityLabel(bucket.name).accessibilityValue("%@%% remaining, %@".localizeWithFormat(arguments: bucket.quota.remainingPercent.formatted(), resetText(bucket.quota.resetAt)))
            if let description = bucket.description {
                Text(description).font(.footnote).foregroundStyle(.secondary)
            }
            Text(resetText(bucket.quota.resetAt)).font(.footnote).foregroundStyle(.secondary)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: RoundedRectangle(cornerRadius: 8))
    }
    private func errorBanner(_ failure: AntigravityUsageError) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message(failure), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            if let hint = hint(failure) {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
    private func message(_ error: AntigravityUsageError) -> String {
        switch error {
        case .cliNotFound: "The agy CLI was not found on this Mac.".localized()
        case .signedOut: "You are not signed in to Antigravity.".localized()
        case .invalidResponse: "Antigravity returned an unreadable usage response.".localized()
        case .processFailed: "Unable to refresh Antigravity usage.".localized()
        case .timeout: "Refreshing Antigravity usage timed out.".localized()
        case .unsupported: "Antigravity usage is unavailable.".localized()
        }
    }
    private func hint(_ error: AntigravityUsageError) -> String? {
        switch error {
        case .cliNotFound: "Install the agy CLI and sign in with agy login.".localized()
        case .signedOut: "Run agy login in Terminal, then refresh.".localized()
        default: nil
        }
    }
    private func resetText(_ date: Date?) -> String {
        date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Reset time unavailable".localized()
    }
}