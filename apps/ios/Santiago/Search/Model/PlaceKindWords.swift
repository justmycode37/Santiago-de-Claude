import Foundation

/// The kinds of place the engine and swisstopo name in English, one by one ("Pharmacy · 120 m · Neuengasse 15"), and what the
/// restaurants serve. The app's language has them in the string catalog, which takes the words from here
/// (scripts/build-string-catalog.mjs), and what the places on the map are called there. The engine's list is in engine/rust/crates/search/src/sources.rs; a kind that is not
/// here (a rare tag of OpenStreetMap) stays in English.
nonisolated enum PlaceKindWords {
    static let all: Set<String> = [
        // Towns and regions
        "City", "Town", "Village", "Suburb", "Quarter", "Neighbourhood", "Hamlet", "Locality", "Dwelling", "Farm", "Square", "Island",
        "Main Region", "Landscape", "Territory", "Toponym swisstopo", "Boundary mark", "Road", "Historical area", "Industrial area",
        // On the way
        "Airport", "Airport terminal", "Airfield", "Heliport", "Other transport", "Entrance and exit", "Interchange", "Petrol station",
        "Fuel", "Charging station", "Car rental", "Car sharing", "Bike rental", "Boat rental", "Car park", "Car park entrance",
        "Public parking ground", "Taxi rank", "Motorway services", "Rest area", "Ticket office", "Chair lift", "Gondola lift", "Ski Lift",
        "Bridge", "Pier", "Marina",
        // Sights and stays
        "Tourist information", "Museum", "Attraction", "Zoo", "Theme park", "Leisure park", "Aquarium", "Gallery", "Viewpoint", "Hotel",
        "Hostel", "Motel", "Guest house", "Holiday apartment", "Chalet", "Mountain hut", "Hut", "Campsite", "Campground", "Caravan site",
        "Picnic site", "Artwork", "Castle", "Monument", "Memorial", "Ruins", "Archaeological site", "Fort", "City gate", "Historic tower",
        "Manor", "Historic building", "Historic site", "Wayside shrine", "Tower", "Observation tower", "Observatory", "Lighthouse",
        "Fountain",
        // Food and going out
        "Restaurant", "Bar", "Pub", "Fast food", "Beer garden", "Ice cream", "Food court", "Brewery", "Winery", "Nightclub", "Casino",
        "Theatre", "Cinema", "Arts centre", "Event venue", "Conference centre", "Exhibition centre", "Dance venue", "Escape room",
        // Health and care
        "Hospital", "Clinic", "Doctor", "Dentist", "Pharmacy", "Drugstore", "Chemist", "Vet", "Physiotherapist", "Psychotherapist",
        "Optometrist", "Medical laboratory", "Health care", "Social facility", "Care home", "Childcare", "Defibrillator",
        "Disaster help point",
        // Schools and offices
        "University", "University building", "College", "School", "Kindergarten", "Library", "Mobile library", "Music school",
        "Language school", "Driving school", "Ski school", "Educational institution", "Town hall", "Courthouse", "Police", "Fire station",
        "Post office", "Embassy", "Community centre", "Prison", "Bank", "Currency exchange", "Government office", "Company", "Insurance",
        "Law office", "Estate agent", "Organisation", "Employment agency", "Office", "Public building", "Building", "Studio",
        "Wastewater treatment plant",
        // Faith
        "Church", "Mosque", "Synagogue", "Temple", "Place of worship", "Monastery", "Cemetery", "Crematorium",
        // Sport and parks
        "Stadium", "Sports centre", "Sports hall", "Sports pitch", "Pitch", "Sports track", "Gym", "Water park", "Swimming pool",
        "Public bath", "Lido", "Bathing place", "Sauna", "Ice rink", "Golf course", "Minigolf", "Bowling", "Riding centre", "Ski area",
        "Park", "Public Parc", "Garden", "Dog park", "Playground", "Nature reserve", "Shelter", "Fire pit",
        // Nature
        "Peak", "Main peak", "Hill", "Main hill", "Hill range", "Massif", "Crest", "Ridge", "Mountain pass", "Glacier", "Cave",
        "Erratic block", "Valley", "Main Valley", "Gorge", "Forest", "Beach", "Headland", "Lake", "Pond", "Reservoir", "Ditch", "Waterfall",
        "Hot spring",
        // Shops
        "Supermarket", "Shopping centre", "Department store", "Convenience store", "Bakery", "Kiosk", "Butcher", "Clothes shop", "Bookshop",
        "Electronics shop", "Bike shop", "Sports shop", "Outdoor shop", "Hairdresser", "Beauty salon", "Florist", "Optician", "Jeweller",
        "Travel agency", "Car dealer", "Car repair", "Furniture shop", "Shoe shop", "Laundry", "Dry cleaner", "Gift shop", "Toy shop",
        "DIY store", "Garden centre", "Wine shop", "Drinks shop", "Cheese shop", "Chocolate shop", "Confectionery", "Delicatessen",
        "Farm shop", "Greengrocer", "Phone shop", "Computer shop", "Stationery shop", "Newsagent", "Tobacconist", "Variety store",
        "Second-hand shop", "Pet shop", "Market", "Shop",
        // What a restaurant serves
        "Regional", "International", "Swiss", "Italian", "Pizza", "Pasta", "French", "German", "Spanish", "Portuguese", "Greek", "Turkish",
        "Kebab", "Lebanese", "Mediterranean", "Asian", "Chinese", "Japanese", "Sushi", "Ramen", "Thai", "Vietnamese", "Korean", "Indian",
        "Tibetan", "Ethiopian", "Eritrean", "African", "American", "Mexican", "Burger", "Steak house", "Barbecue", "Chicken", "Fish",
        "Seafood", "Fondue", "Sandwich", "Salad", "Breakfast", "Coffee shop", "Cake", "Crepe", "Vegan", "Vegetarian", "Vegan options",
        "Vegetarian options",
        // On the map (apps/web/src/map-layers.ts), where it has another word than the search
        "Public toilet", "Public toilet (Nette Toilette)", "Water point", "Shower", "Defibrillator (AED)", "Emergency phone",
        "Blood donation", "Public bookcase", "Free Wi-Fi", "Internet café", "Social services", "Social centre",
        "Child and family protection", "Youth services", "Elderly care", "Job centre", "Charity", "NGO", "Give box", "City office",
        "Cantonal office", "Federal office", "Polling station", "Post box", "Phone charging", "Public phone", "Food sharing", "Bench",
        "Waiting room", "Cash machine (ATM)", "Money transfer", "Grocery", "Daycare", "Children’s services", "Secondary school",
        "Vocational school", "Bike share (Velospot)", "Bike station", "Bike repair station", "Bike tube vending machine", "EV charging",
        "Bus or tram stop", "Ticket machine", "Ticket validator", "Railway station", "Platform sector sign", "Station facilities",
        "Recycling centre", "Disability services", "Tactile safety line", "Talking information point", "Sports facility", "Public art",
        "Allotment gardens", "Coworking space", "Milestone", "Sight", "IT services",
    ]
}
