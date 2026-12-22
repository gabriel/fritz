import Foundation
import Fritz

/// Each service owns one fixed operation. Chat supplies values, never request structure or credentials.
struct KeyedAPI: Identifiable, Sendable {
    enum Auth: Sendable {
        case header(String)
        case authorization(String)
    }

    enum Input: Sendable {
        case query(String)
        case json(@Sendable (String) -> [String: Any])
        case form
        case deepL, googleTranslate
    }

    enum Output: Sendable {
        case records(String, String, single: Bool = false)
        case translation(String)
        case mp3
        case encodedMP3
    }

    let id: String
    let name: String
    let category: APICategory
    let topic: String
    let endpoint: String
    let documentation: String
    let auth: Auth
    let headers: [String: String]
    let input: Input
    let output: Output

    private init(_ id: String, _ name: String, _ category: APICategory, _ topic: String,
                 _ endpoint: String, _ documentation: String, auth: Auth = .authorization("Bearer"),
                 headers: [String: String] = [:], input: Input, output: Output) {
        self.id = id
        self.name = name
        self.category = category
        self.topic = topic
        self.endpoint = endpoint
        self.documentation = documentation
        self.auth = auth
        self.headers = headers
        self.input = input
        self.output = output
    }

    var tool: DesktopIntegrations.Tool {
        switch output {
        case .records: .apiLookup
        case .translation: .apiTranslate
        case .mp3, .encodedMP3: .apiSpeech
        }
    }

    static let all: [Self] = [
        .init("deepgram", "Deepgram", .audio, "Text to speech · Aura 2 Thalia",
              "https://api.deepgram.com/v1/speak?model=aura-2-thalia-en&encoding=mp3",
              "https://developers.deepgram.com/reference/text-to-speech/speak-request", auth: .authorization("Token"),
              input: .json { ["text": $0] }, output: .mp3),
        .init("fish_audio", "Fish Audio", .audio, "Text to speech · S3 Pro",
              "https://api.fish.audio/v1/tts", "https://docs.fish.audio/features/text-to-speech",
              headers: ["model": "s3-pro"], input: .json { ["text": $0, "format": "mp3"] }, output: .mp3),
        .init("mistral_voxtral", "Mistral Voxtral", .audio, "Text to speech · Jane",
              "https://api.mistral.ai/v1/audio/speech", "https://docs.mistral.ai/studio/audio/text-to-speech/generate-speech",
              input: .json { ["model": "voxtral-mini-tts-3-0", "input": $0, "voice_id": "gb_jane_neutral",
                              "response_format": "mp3"] }, output: .encodedMP3),
        .init("speechify", "Speechify", .audio, "Text to speech · Geffen",
              "https://api.speechify.ai/v1/audio/speech", "https://docs.speechify.ai/build/api-reference/v1/audio/speech",
              input: .json { ["input": $0, "model": "simba-3.5", "voice_id": "geffen_32", "audio_format": "mp3"] },
              output: .encodedMP3),
        .init("cartesia", "Cartesia", .audio, "Text to speech · Sonic 3.6",
              "https://api.cartesia.ai/tts/bytes", "https://docs.cartesia.ai/api-reference/tts/bytes",
              headers: ["Cartesia-Version": "2026-08-14"],
              input: .json { ["model_id": "sonic-3.6", "transcript": $0, "voice": "db6b0ed5-d5d3-463d-ae85-518a07d3c2b4",
                              "output_format": ["container": "mp3", "sample_rate": 44100, "bit_rate": 128000]] },
              output: .mp3),
        .init("deepl_free", "DeepL Free", .languages, "Translation with the Free API",
              "https://api-free.deepl.com/v2/translate", "https://developers.deepl.com/docs/getting-started/quickstart",
              auth: .authorization("DeepL-Auth-Key"), input: .deepL, output: .translation("translations.0.text")),
        .init("deepl_pro", "DeepL Pro", .languages, "Translation with the Pro API",
              "https://api.deepl.com/v2/translate", "https://developers.deepl.com/docs/getting-started/quickstart",
              auth: .authorization("DeepL-Auth-Key"), input: .deepL, output: .translation("translations.0.text")),
        .init("google_translate", "Google Cloud Translation", .languages, "Text translation",
              "https://translation.googleapis.com/language/translate/v2", "https://cloud.google.com/translate/docs/reference/rest/v2/translate",
              auth: .header("X-Goog-Api-Key"), input: .googleTranslate, output: .translation("data.translations.0.translatedText")),
        .init("brave_web", "Brave Search", .web, "Web pages",
              "https://api.search.brave.com/res/v1/web/search?count=5", "https://api-dashboard.search.brave.com/app/documentation/web-search/get-started", auth: .header("X-Subscription-Token"),
              input: .query("q"),
              output: .records("web.results", "title url description")),
        .init("tavily_web", "Tavily", .web, "Web search with excerpts",
              "https://api.tavily.com/search", "https://docs.tavily.com/documentation/api-reference/endpoint/search",
              input: .json { ["query": $0, "max_results": 5] },
              output: .records("results", "title url content")),
        .init("exa_web", "Exa", .web, "Semantic web search",
              "https://api.exa.ai/search", "https://docs.exa.ai/reference/search", auth: .header("x-api-key"),
              input: .json { ["query": $0, "numResults": 5, "contents": ["highlights": true]] },
              output: .records("results", "title url highlights")),
        .init("perplexity_search", "Perplexity Search", .web, "Web results and snippets",
              "https://api.perplexity.ai/search", "https://docs.perplexity.ai/api-reference/search-post",
              input: .json { ["query": $0, "max_results": 5] },
              output: .records("results", "title url snippet date")),
        .init("firecrawl_web", "Firecrawl", .web, "Web results",
              "https://api.firecrawl.dev/v2/search", "https://docs.firecrawl.dev/api-reference/endpoint/search",
              input: .json { ["query": $0, "limit": 5] },
              output: .records("data.web", "title url description")),
        .init("parallel_web", "Parallel", .web, "Web research and excerpts",
              "https://api.parallel.ai/v1/search", "https://docs.parallel.ai/search/search-quickstart", auth: .header("x-api-key"),
              input: .json { ["objective": $0, "search_queries": [$0], "advanced_settings": ["max_results": 5]] },
              output: .records("results", "title url excerpts publish_date")),
        .init("valyu_web", "Valyu", .web, "Web research",
              "https://api.valyu.ai/v1/search", "https://valyu.mintlify.app/api-reference/overview", auth: .header("x-api-key"),
              input: .json { ["query": $0, "max_num_results": 5, "search_type": "web"] },
              output: .records("results", "title url content")),
        .init("linkup_web", "Linkup", .web, "Standard web search",
              "https://api.linkup.so/v1/search", "https://docs.linkup.so/pages/changelog/default-max-results",
              input: .json { ["q": $0, "depth": "standard", "outputType": "searchResults", "maxResults": 5] },
              output: .records("results", "name url content")),
        .init("you_web", "You.com", .web, "Web and news results",
              "https://api.you.com/v1/search", "https://you.com/docs/guides/search", auth: .header("x-api-key"),
              input: .json { ["query": $0, "count": 5] },
              output: .records("results.web", "title url description snippets")),
        .init("serper_google", "Serper", .web, "Google organic results",
              "https://google.serper.dev/search", "https://serper.dev/", auth: .header("x-api-key"),
              input: .json { ["q": $0, "num": 10] },
              output: .records("organic", "title link snippet")),
        .init("newsapi_articles", "NewsAPI", .news, "News articles",
              "https://newsapi.org/v2/everything?pageSize=5", "https://newsapi.org/docs/endpoints/everything", auth: .header("x-api-key"),
              input: .query("q"),
              output: .records("articles", "title description url source.name publishedAt")),
        .init("gnews_articles", "GNews", .news, "News headlines and sources",
              "https://gnews.io/api/v4/search?max=5", "https://docs.gnews.io/endpoints/search-endpoint", auth: .header("x-api-key"),
              input: .query("q"),
              output: .records("articles", "title description url source.name publishedAt")),
        .init("currents_news", "Currents", .news, "News by keyword",
              "https://api.currentsapi.services/v1/search?page_size=5", "https://currentsapi.services/en/examples",
              input: .query("keywords"),
              output: .records("news", "title description url published")),
        .init("newsdata_articles", "NewsData.io", .news, "Recent articles",
              "https://newsdata.io/api/2/news", "https://newsdata.io/documentation/first-api-request", auth: .header("X-ACCESS-KEY"),
              input: .query("q"),
              output: .records("results", "title url meta_description source.name published_at")),
        .init("notion_titles", "Notion", .workspace, "Shared pages by title",
              "https://api.notion.com/v1/search", "https://developers.notion.com/reference/post-search",
              headers: ["Notion-Version": "2026-03-11"],
              input: .json { ["query": $0, "page_size": 5, "filter": ["property": "object", "value": "page"]] },
              output: .records("results", "pageTitle url last_edited_time")),
        .init("slack_messages", "Slack", .workspace, "Messages with a search-enabled user token",
              "https://slack.com/api/search.messages?count=5", "https://docs.slack.dev/reference/methods/search.messages",
              input: .query("query"),
              output: .records("messages.matches", "text channel.name permalink ts")),
        .init("linear_issues", "Linear", .workspace, "Issues by title",
              "https://api.linear.app/graphql", "https://linear.app/developers/graphql", auth: .header("Authorization"),
              input: .json { ["query": "query($term: String!) { issues(first: 5, filter: { title: { containsIgnoreCase: $term } }) { nodes { identifier title url state { name } } } }", "variables": ["term": $0]] },
              output: .records("data.issues.nodes", "identifier title url state.name")),
        .init("dropbox_files", "Dropbox", .workspace, "Files by name",
              "https://api.dropboxapi.com/2/files/search_v2", "https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/search-v-2",
              input: .json { ["query": $0, "options": ["filename_only": true, "max_results": 5]] },
              output: .records("matches", "metadata.metadata.name metadata.metadata.path_display metadata.metadata.server_modified")),
        .init("box_files", "Box", .workspace, "Files by name",
              "https://api.box.com/2.0/search?limit=5&type=file&content_types=name", "https://developer.box.com/guides/search/index",
              input: .query("query"),
              output: .records("entries", "id name description")),
        .init("hubspot_contacts", "HubSpot", .workspace, "CRM contacts",
              "https://api.hubapi.com/crm/objects/2026-09/contacts/search", "https://developers.hubspot.com/docs/api-reference/latest/crm/search-the-crm",
              input: .json { ["query": $0, "limit": 5, "properties": ["firstname", "lastname", "email"]] },
              output: .records("results", "properties.firstname properties.lastname properties.email")),
        .init("todoist_tasks", "Todoist", .workspace, "Tasks matching a Todoist filter",
              "https://api.todoist.com/api/v1/tasks/filter?limit=5", "https://developer.todoist.com/",
              input: .query("query"),
              output: .records("results", "content due.date priority id")),
        .init("gitlab_projects", "GitLab", .developer, "GitLab.com projects",
              "https://gitlab.com/api/v4/projects?per_page=5&simple=true", "https://docs.gitlab.com/api/projects/", auth: .header("PRIVATE-TOKEN"),
              input: .query("search"),
              output: .records("", "name_with_namespace description web_url")),
        .init("huggingface_models", "Hugging Face", .developer, "Machine learning models",
              "https://huggingface.co/api/models?limit=5", "https://huggingface.co/docs/hub/api",
              input: .query("search"),
              output: .records("", "id pipeline_tag likes downloads")),
        .init("semantic_scholar_papers", "Semantic Scholar", .research, "Research papers and citation counts",
              "https://api.semanticscholar.org/graph/v1/paper/search?limit=5&fields=title,year,url,citationCount,abstract", "https://webflow.semanticscholar.org/product/api/tutorial", auth: .header("x-api-key"),
              input: .query("query"),
              output: .records("data", "title year url citationCount abstract")),
        .init("core_papers", "CORE", .research, "Open access papers",
              "https://api.core.ac.uk/v3/search/works?limit=5", "https://core.ac.uk/services/api",
              input: .query("q"),
              output: .records("results", "title doi yearPublished downloadUrl abstract")),
        .init("google_books", "Google Books", .reference, "Books and authors",
              "https://www.googleapis.com/books/v1/volumes?maxResults=5", "https://developers.google.com/books/docs/v1/reference/volumes/list", auth: .header("X-Goog-Api-Key"),
              input: .query("q"),
              output: .records("items", "volumeInfo.title volumeInfo.authors volumeInfo.publishedDate volumeInfo.infoLink")),
        .init("google_places", "Google Places", .places, "Places by name or location",
              "https://places.googleapis.com/v1/places:searchText", "https://developers.google.com/maps/documentation/places/web-service/text-search", auth: .header("X-Goog-Api-Key"),
              headers: ["X-Goog-FieldMask": "places.displayName,places.formattedAddress,places.googleMapsUri"],
              input: .json { ["textQuery": $0, "pageSize": 5] },
              output: .records("places", "displayName.text formattedAddress googleMapsUri")),
        .init("yelp_businesses_by_location", "Yelp", .places, "Local businesses by city or address",
              "https://api.yelp.com/v3/businesses/search?limit=5", "https://docs.developer.yelp.com/reference/v3_business_search",
              input: .query("location"),
              output: .records("businesses", "name rating review_count location.display_address url")),
        .init("foursquare_places_near_city", "Foursquare", .places, "Places near a city",
              "https://places-api.foursquare.com/places/search?limit=5", "https://docs.foursquare.com/fsq-developers-places/reference/authentication",
              headers: ["X-Places-Api-Version": "2025-06-17"],
              input: .query("near"),
              output: .records("results", "name location.formatted_address latitude longitude")),
        .init("national_park_service", "National Park Service", .places, "US national parks",
              "https://developer.nps.gov/api/v1/parks?limit=5", "https://home.nps.gov/subjects/developer/guides.htm", auth: .header("x-api-key"),
              input: .query("q"),
              output: .records("data", "fullName url states description")),
        .init("predicthq_events", "PredictHQ", .places, "Events by keyword",
              "https://api.predicthq.com/v1/events/?limit=5", "https://docs.predicthq.com/api/events/search-events",
              input: .query("q"),
              output: .records("results", "title category start end country")),
        .init("tomorrow_io_weather", "Tomorrow.io", .weather, "Current weather by location in metric units",
              "https://api.tomorrow.io/v4/weather/realtime?units=metric", "https://docs.tomorrow.io/reference/realtime-weather", auth: .header("apikey"),
              input: .query("location"),
              output: .records("", "location.name data.time data.values.temperature data.values.humidity data.values.windSpeed data.values.weatherCode", single: true)),
        .init("spoonacular_recipes", "Spoonacular", .food, "Recipes by keyword",
              "https://api.spoonacular.com/recipes/complexSearch?number=5&addRecipeInformation=true", "https://spoonacular.com/food-api/docs", auth: .header("x-api-key"),
              input: .query("query"),
              output: .records("results", "title sourceUrl readyInMinutes servings")),
        .init("usda_foods", "USDA FoodData Central", .food, "Food and nutrition records",
              "https://api.nal.usda.gov/fdc/v1/foods/search?pageSize=5", "https://fdc.nal.usda.gov/api-guide/", auth: .header("x-api-key"),
              input: .query("query"),
              output: .records("foods", "description fdcId brandOwner foodCategory ingredients")),
        .init("api_ninjas_nutrition", "API Ninjas", .food, "Nutrition by food and portion",
              "https://api.api-ninjas.com/v1/nutrition", "https://api-ninjas.com/api/nutrition", auth: .header("x-api-key"),
              input: .query("query"),
              output: .records("", "name serving_size_g calories protein_g carbohydrates_total_g fat_total_g")),
        .init("finnhub_symbols", "Finnhub", .finance, "Stock symbols by company name",
              "https://finnhub.io/api/v1/search", "https://finnhub.io/docs/api", auth: .header("X-Finnhub-Token"),
              input: .query("q"),
              output: .records("result", "description displaySymbol symbol type")),
        .init("twelve_data_symbols", "Twelve Data", .finance, "Financial instruments by name or ticker",
              "https://api.twelvedata.com/symbol_search?outputsize=5", "https://twelvedata.com/docs", auth: .authorization("apikey"),
              input: .query("symbol"),
              output: .records("data", "symbol instrument_name exchange currency instrument_type")),
        .init("massive_tickers", "Massive", .finance, "Active market tickers",
              "https://api.massive.com/v3/reference/tickers?active=true&limit=5", "https://massive.com/docs/rest/stocks/tickers/all-tickers",
              input: .query("search"),
              output: .records("results", "ticker name market primary_exchange type")),
        .init("coingecko_coins", "CoinGecko", .finance, "Crypto assets with a Demo API key",
              "https://api.coingecko.com/api/v3/search", "https://docs.coingecko.com/", auth: .header("x-cg-demo-api-key"),
              input: .query("query"),
              output: .records("coins", "id name symbol market_cap_rank")),
        .init("ball_dont_lie_nba_players", "BALLDONTLIE", .sports, "NBA players by name",
              "https://api.balldontlie.io/v1/players?per_page=5", "https://nba.balldontlie.io/", auth: .header("Authorization"),
              input: .query("search"),
              output: .records("data", "first_name last_name position team.full_name")),
        .init("api_football_teams", "API-Football", .sports, "Football teams by name",
              "https://v3.football.api-sports.io/teams", "https://api-sports.io/documentation/football/v3", auth: .header("x-apisports-key"),
              input: .query("search"),
              output: .records("response", "team.name team.country team.founded venue.name venue.city")),
        .init("pexels_photos", "Pexels", .culture, "Photo links and photographers",
              "https://api.pexels.com/v1/search?per_page=5", "https://www.pexels.com/api/documentation/", auth: .header("Authorization"),
              input: .query("query"),
              output: .records("photos", "alt url photographer photographer_url")),
        .init("tmdb_titles", "TMDB", .culture, "Movies, series and people with a read token",
              "https://api.themoviedb.org/3/search/multi", "https://developer.themoviedb.org/reference/search-multi",
              input: .query("query"),
              output: .records("results", "title name media_type release_date first_air_date overview id")),
        .init("youtube_videos", "YouTube", .culture, "Videos and channels",
              "https://www.googleapis.com/youtube/v3/search?part=snippet&type=video&maxResults=5", "https://developers.google.com/youtube/data/reference/rest/v3/search/list", auth: .header("X-Goog-Api-Key"),
              input: .query("q"),
              output: .records("items", "id.videoId snippet.title snippet.channelTitle snippet.publishedAt")),
        .init("listen_notes_podcasts", "Listen Notes", .culture, "Podcasts by keyword",
              "https://listen-api.listennotes.com/api/v2/search?type=podcast", "https://www.listennotes.com/api/docs/", auth: .header("X-ListenAPI-Key"),
              input: .query("q"),
              output: .records("results", "title_original publisher_original listennotes_url")),
        .init("spotify_tracks", "Spotify", .culture, "Music tracks with an access token",
              "https://api.spotify.com/v1/search?type=track&limit=5&market=US", "https://developer.spotify.com/personal/documentation/web-api/reference/search",
              input: .query("q"),
              output: .records("tracks.items", "name artists.0.name album.name external_urls.spotify")),
        .init("vimeo_videos", "Vimeo", .culture, "Videos by keyword",
              "https://api.vimeo.com/videos?per_page=5&fields=name,link,user.name,duration", "https://developer.vimeo.com/api/reference/",
              input: .query("query"),
              output: .records("data", "name link user.name duration")),
        .init("ebay_products", "eBay", .shopping, "US marketplace listings with an application token",
              "https://api.ebay.com/buy/browse/v1/item_summary/search?limit=5", "https://developer.ebay.com/api-docs/buy/browse/resources/item_summary/methods/search",
              input: .query("q"),
              output: .records("itemSummaries", "title price.value price.currency itemWebUrl condition")),
        .init("detect_language", "Detect Language", .languages, "Identify the language of a short sample",
              "https://ws.detectlanguage.com/v3/detect", "https://detectlanguage.com/documentation/v3",
              input: .form,
              output: .records("", "language score")),
    ]
}

extension KeyedAPI {
    enum Reply: Sendable {
        case records([[String: String]])
        case translation(String)
        case audio(Data)
    }

    private func request(_ text: String, target: String, key: String) throws -> URLRequest {
        var request = try APITransport.request(endpoint)
        func post(_ body: [String: Any]) throws {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        switch input {
        case .query(let parameter):
            request = try APITransport.request(endpoint, parameter: parameter, query: text)
        case .form:
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var form = URLComponents()
            form.queryItems = [URLQueryItem(name: "q", value: text)]
            request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        case .json(let make): try post(make(text))
        case .deepL: try post(["text": [text], "target_lang": target.uppercased()])
        case .googleTranslate: try post(["q": text, "target": target, "format": "text"])
        }
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        if case .mp3 = output { request.setValue("audio/mpeg", forHTTPHeaderField: "Accept") }
        switch auth {
        case .header(let field): request.setValue(key, forHTTPHeaderField: field)
        case .authorization(let scheme): request.setValue("\(scheme) \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func run(_ text: String, target: String, key: String, using transport: APITransport) async throws -> Reply {
        let request = try request(text, target: target, key: key)
        let response: APITransport.Response = switch output {
        case .mp3: .mp3
        case .encodedMP3: .encodedMP3
        default: .json
        }
        let data = try await transport.fetch(request, service: name, response: response)
        if response == .mp3 { return .audio(data) }
        let invalid = AgentFailure(message: "\(name) returned an unexpected response. Check the key, permissions and input.")
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw invalid }
        let object = root as? [String: Any]
        guard object?["error"] == nil, object?["ok"] as? Bool != false,
              object?["success"] as? Bool != false else { throw invalid }
        if let errors = object?["errors"] as? [String: Any], !errors.isEmpty { throw invalid }
        if let errors = object?["errors"] as? [Any], !errors.isEmpty { throw invalid }
        switch output {
        case .records(let path, let fields, let single):
            if id == "google_places", object?.isEmpty == true { return .records([]) }
            if id == "google_books" || id == "ebay_products",
               (object?["totalItems"] ?? object?["total"]) as? Int == 0 { return .records([]) }
            let projection = APIRecords(name: name, results: path, fields: fields.split(separator: " ").map(String.init))
            let rows = try projection.read(root, single: single, excluding: key)
            return .records(rows)
        case .translation(let path):
            guard let result = APIRecords.value(path, in: root) as? String, !result.isEmpty,
                  result.utf8.count <= 16_384, !result.contains(key) else { throw invalid }
            return .translation(result)
        case .encodedMP3:
            guard let encoded = object?["audio_data"] as? String,
                  let bytes = Data(base64Encoded: encoded), bytes.count <= 16 * 1_048_576,
                  APITransport.isMP3(bytes) else { throw invalid }
            return .audio(bytes)
        case .mp3: throw invalid
        }
    }
}
