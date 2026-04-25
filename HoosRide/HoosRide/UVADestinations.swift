import Foundation
import CoreLocation

/// Curated UVA campus and Charlottesville destinations that users search for
/// using shorthand names. These bypass Apple's geocoder for faster, more
/// accurate results.
enum UVADestinations {
    /// A known campus/area destination with its canonical name and location.
    struct KnownDestination: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let subtitle: String
        let coordinate: CLLocationCoordinate2D
        /// The nearest transit stop ID, if known
        let nearestStopID: String?
        /// Aliases that should match this destination
        let aliases: [String]
    }

    /// All known destinations. Searched via prefix/substring match on aliases.
    static let all: [KnownDestination] = [
        // Academic Buildings
        KnownDestination(
            name: "Rice Hall",
            subtitle: "Computer Science Building",
            coordinate: CLLocationCoordinate2D(latitude: 38.0320, longitude: -78.5110),
            nearestStopID: nil,
            aliases: ["rice", "rice hall", "cs building", "computer science"]
        ),
        KnownDestination(
            name: "Thornton Hall",
            subtitle: "Engineering School",
            coordinate: CLLocationCoordinate2D(latitude: 38.0332, longitude: -78.5095),
            nearestStopID: nil,
            aliases: ["thornton", "engineering"]
        ),
        KnownDestination(
            name: "Clark Hall",
            subtitle: "Environmental Sciences",
            coordinate: CLLocationCoordinate2D(latitude: 38.0325, longitude: -78.5070),
            nearestStopID: nil,
            aliases: ["clark hall", "clark"]
        ),
        KnownDestination(
            name: "Chemistry Building",
            subtitle: "McCormick Rd",
            coordinate: CLLocationCoordinate2D(latitude: 38.03417, longitude: -78.51170),
            nearestStopID: "89745",
            aliases: ["chem", "chemistry", "chemistry building"]
        ),
        KnownDestination(
            name: "Gilmer Hall",
            subtitle: "Biology Building",
            coordinate: CLLocationCoordinate2D(latitude: 38.0334, longitude: -78.5087),
            nearestStopID: nil,
            aliases: ["gilmer", "bio", "biology"]
        ),
        KnownDestination(
            name: "Newcomb Hall",
            subtitle: "Student Center",
            coordinate: CLLocationCoordinate2D(latitude: 38.0367, longitude: -78.5047),
            nearestStopID: nil,
            aliases: ["newcomb", "student center", "student union"]
        ),
        KnownDestination(
            name: "Cabell Hall",
            subtitle: "Music & Performing Arts",
            coordinate: CLLocationCoordinate2D(latitude: 38.0321, longitude: -78.5041),
            nearestStopID: "50056",
            aliases: ["cabell", "cabell hall"]
        ),

        // Dining
        KnownDestination(
            name: "O-Hill Dining Hall",
            subtitle: "Observatory Hill",
            coordinate: CLLocationCoordinate2D(latitude: 38.03390, longitude: -78.51424),
            nearestStopID: "50044",
            aliases: ["o-hill", "ohill", "observatory hill dining", "o hill"]
        ),
        KnownDestination(
            name: "Runk Dining Hall",
            subtitle: "Hereford Residential College",
            coordinate: CLLocationCoordinate2D(latitude: 38.02945, longitude: -78.51952),
            nearestStopID: "50054",
            aliases: ["runk", "runk dining", "hereford dining"]
        ),
        KnownDestination(
            name: "Newcomb Dining",
            subtitle: "Newcomb Hall",
            coordinate: CLLocationCoordinate2D(latitude: 38.0367, longitude: -78.5047),
            nearestStopID: nil,
            aliases: ["newcomb dining"]
        ),

        // Housing
        KnownDestination(
            name: "Gooch/Dillard",
            subtitle: "First-Year Dorms",
            coordinate: CLLocationCoordinate2D(latitude: 38.02933, longitude: -78.51643),
            nearestStopID: "50043",
            aliases: ["gooch", "dillard", "gooch dillard"]
        ),
        KnownDestination(
            name: "Hereford",
            subtitle: "Residential College",
            coordinate: CLLocationCoordinate2D(latitude: 38.03050, longitude: -78.51960),
            nearestStopID: "50052",
            aliases: ["hereford", "hereford college"]
        ),
        KnownDestination(
            name: "McCormick Rd Dorms",
            subtitle: "Old Dorms",
            coordinate: CLLocationCoordinate2D(latitude: 38.03443, longitude: -78.51180),
            nearestStopID: "89746",
            aliases: ["mccormick dorms", "old dorms", "mccormick road dorms"]
        ),

        // Sports & Recreation
        KnownDestination(
            name: "Scott Stadium",
            subtitle: "Virginia Football",
            coordinate: CLLocationCoordinate2D(latitude: 38.0322, longitude: -78.5129),
            nearestStopID: "78181",
            aliases: ["scott stadium", "stadium", "football", "football stadium"]
        ),
        KnownDestination(
            name: "John Paul Jones Arena",
            subtitle: "JPJ — Basketball & Events",
            coordinate: CLLocationCoordinate2D(latitude: 38.04585, longitude: -78.50867),
            nearestStopID: "50081",
            aliases: ["jpj", "john paul jones", "jpj arena", "arena", "basketball"]
        ),
        KnownDestination(
            name: "Aquatic & Fitness Center",
            subtitle: "AFC — North Grounds",
            coordinate: CLLocationCoordinate2D(latitude: 38.05074, longitude: -78.51257),
            nearestStopID: "50076",
            aliases: ["afc", "gym", "aquatic fitness", "north grounds rec", "rec center"]
        ),

        // Landmarks
        KnownDestination(
            name: "The Rotunda",
            subtitle: "Historic Heart of Grounds",
            coordinate: CLLocationCoordinate2D(latitude: 38.0356, longitude: -78.5034),
            nearestStopID: nil,
            aliases: ["rotunda", "the rotunda"]
        ),
        KnownDestination(
            name: "The Lawn",
            subtitle: "UNESCO World Heritage Site",
            coordinate: CLLocationCoordinate2D(latitude: 38.0345, longitude: -78.5035),
            nearestStopID: nil,
            aliases: ["lawn", "the lawn"]
        ),

        // Medical
        KnownDestination(
            name: "UVA Medical Center",
            subtitle: "University Hospital",
            coordinate: CLLocationCoordinate2D(latitude: 38.03177, longitude: -78.49807),
            nearestStopID: "50059",
            aliases: ["hospital", "medical center", "uva hospital", "university hospital", "er", "emergency room"]
        ),

        // Libraries
        KnownDestination(
            name: "Alderman Library",
            subtitle: "Main Library",
            coordinate: CLLocationCoordinate2D(latitude: 38.0360, longitude: -78.5053),
            nearestStopID: nil,
            aliases: ["alderman", "library", "main library"]
        ),
        KnownDestination(
            name: "Clemons Library",
            subtitle: "Undergraduate Library",
            coordinate: CLLocationCoordinate2D(latitude: 38.0358, longitude: -78.5068),
            nearestStopID: nil,
            aliases: ["clemons", "clems"]
        ),

        // Graduate/Professional Schools
        KnownDestination(
            name: "Law School",
            subtitle: "North Grounds",
            coordinate: CLLocationCoordinate2D(latitude: 38.05203, longitude: -78.51017),
            nearestStopID: "50064",
            aliases: ["law school", "law", "north grounds"]
        ),
        KnownDestination(
            name: "Darden School of Business",
            subtitle: "North Grounds",
            coordinate: CLLocationCoordinate2D(latitude: 38.05190, longitude: -78.50980),
            nearestStopID: "50060",
            aliases: ["darden", "business school", "darden school"]
        ),

        // Shopping & Off-Campus
        KnownDestination(
            name: "Barracks Road Shopping Center",
            subtitle: "Arlington Blvd",
            coordinate: CLLocationCoordinate2D(latitude: 38.04880, longitude: -78.50523),
            nearestStopID: "50046",
            aliases: ["barracks", "barracks road", "barracks road shopping", "barracks shopping center"]
        ),
        KnownDestination(
            name: "The Corner",
            subtitle: "Shops & Restaurants on University Ave",
            coordinate: CLLocationCoordinate2D(latitude: 38.0363, longitude: -78.4997),
            nearestStopID: nil,
            aliases: ["the corner", "corner"]
        ),
        KnownDestination(
            name: "Downtown Mall",
            subtitle: "Charlottesville Downtown Pedestrian Mall",
            coordinate: CLLocationCoordinate2D(latitude: 38.0293, longitude: -78.4775),
            nearestStopID: nil,
            aliases: ["downtown", "downtown mall", "mall", "pedestrian mall"]
        ),

        // Parking
        KnownDestination(
            name: "Emmet/Ivy Garage",
            subtitle: "Parking Garage",
            coordinate: CLLocationCoordinate2D(latitude: 38.04113, longitude: -78.50635),
            nearestStopID: "80295",
            aliases: ["eig", "emmet ivy garage", "parking garage", "ivy garage"]
        ),
        KnownDestination(
            name: "Central Grounds Garage",
            subtitle: "Parking Garage",
            coordinate: CLLocationCoordinate2D(latitude: 38.03600, longitude: -78.50794),
            nearestStopID: "79200",
            aliases: ["central grounds garage", "central garage"]
        ),

        // Health
        KnownDestination(
            name: "Fontaine Research Park",
            subtitle: "Health Research Complex",
            coordinate: CLLocationCoordinate2D(latitude: 38.02563, longitude: -78.52515),
            nearestStopID: "101112",
            aliases: ["fontaine", "fontaine research", "research park"]
        ),
    ]

    /// Search known destinations by query string. Returns matches sorted by relevance.
    static func search(query: String) -> [KnownDestination] {
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }

        // Score each destination
        var scored: [(dest: KnownDestination, score: Int)] = []

        for dest in all {
            var bestScore = 0

            for alias in dest.aliases {
                if alias == q {
                    bestScore = max(bestScore, 100)  // Exact match
                } else if alias.hasPrefix(q) {
                    bestScore = max(bestScore, 80)   // Prefix match
                } else if alias.contains(q) {
                    bestScore = max(bestScore, 60)   // Substring match
                } else if q.contains(alias) {
                    bestScore = max(bestScore, 40)   // Query contains alias
                }
            }

            // Also check the canonical name
            let nameLower = dest.name.lowercased()
            if nameLower.hasPrefix(q) {
                bestScore = max(bestScore, 70)
            } else if nameLower.contains(q) {
                bestScore = max(bestScore, 50)
            }

            if bestScore > 0 {
                scored.append((dest, bestScore))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .map(\.dest)
    }
}
