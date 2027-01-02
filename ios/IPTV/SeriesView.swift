import SwiftUI

/// One series: season pills and the episode list. A wide container shows the poster and name in a left column
/// and the episodes on the right; a narrow one stacks them.
struct SeriesView: View {
    let series: VodItem
    @Environment(Library.self) private var library
    @State private var seasons: [(season: Int, episodes: [Episode])] = []
    @State private var picked: Int?
    @State private var loaded = false

    init(series: VodItem) { self.series = series }

    private var episodes: [Episode] {
        guard let picked = picked else { return [] }
        return seasons.first(where: { $0.season == picked })?.episodes ?? []
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            ScrollView {
                if wide {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 12) {
                            Poster(item: series, width: min(260, geo.size.width * 0.28))
                            Text(series.name).font(.title3.weight(.bold))
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            content(stillWidth: 200)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(Layout.pad)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 14) {
                            Poster(item: series, width: 110)
                            Text(series.name).font(.title3.weight(.bold)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        content(stillWidth: 140)
                    }
                    .padding(Layout.pad)
                }
            }
        }
        .background(Color.page)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let list = await library.episodes(of: series)
            seasons = list
            picked = list.first?.season
            loaded = true
        }
    }

    @ViewBuilder
    private func content(stillWidth: CGFloat) -> some View {
        if !loaded {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
        } else {
            pills
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(episodes) { e in row(e, stillWidth: stillWidth) }
            }
        }
    }

    private var pills: some View {
        let numbers = seasons.map { $0.season }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(numbers, id: \.self) { n in
                    Button { picked = n } label: {
                        Text("Season \(n)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(picked == n ? Color.onBrand : Color.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(picked == n ? Color.brand : Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func row(_ e: Episode, stillWidth: CGFloat) -> some View {
        Button { Player.playEpisode(e, of: series, seasons: seasons, library: library) } label: {
            HStack(alignment: .center, spacing: 12) {
                still(e, width: stillWidth)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("E\(e.number)").foregroundStyle(.secondary)
                    if !e.title.isEmpty { Text(e.title).lineLimit(2) }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private func still(_ e: Episode, width: CGFloat) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(stillImage(e))
            .overlay(alignment: .bottom) {
                if let p = library.progress("e:" + e.id) { ProgressBar(fraction: p) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(width: width)
    }

    @ViewBuilder
    private func stillImage(_ e: Episode) -> some View {
        if let url = URL(string: e.image), Feed.isWeb(e.image) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    ZStack {
                        Color.black
                        image.resizable().scaledToFill()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
            }
        }
    }
}
