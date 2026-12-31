module Request exposing (Branch(..), Delivery(..), File(..), Form(..), PullNumber, Request(..), Review(..), TabRequest(..), encode)

{-| Everything the app asks of the bridge (design doc, Architecture, Port protocol), and the
only place that says how a request is written: each has a tag, the fields it needs, and an id
its answer repeats. Shared fixtures (tests/fixtures/requests.json) check that this encoder
produces what the bridge reads.
-}

import Edit exposing (Edit)
import Json.Encode as E
import Query exposing (Query)
import Route exposing (Source)


type Request
    = SignIn String
    | SignInWithGitHub
    | SignOut
    | Forks
    | Refs { owner : String, repo : String }
    | Pulls
    | Pull PullNumber
    | Copy String
      -- about the tab whose file is the database of this name
    | About String TabRequest


type TabRequest
    = Open File
    | Close
    | Rename String
    | Query Query
    | Apply Edit
    | Undo
    | Redo
    | Changes
    | Revert { indexes : List Int, expected : Int }
    | Compare Source
    | BringIn { from : Source, dropped : List Int, expected : Int }
    | Example { schema : String, seed : Int, depth : Int, open : List (List String) }
      -- all of it, however deep: a few megabytes, which stay out of Elm
    | DeliverExample Delivery { schema : String, seed : Int }
    | Definition String
    | DeliverDefinition Delivery String
    | Export Form
    | Save Branch { message : String }
    | OpenPull String
    | Review PullNumber { review : Review, body : String }
    | Merge PullNumber


type File
    = From Source
      -- read from disk
    | Text String


type alias PullNumber =
    { repo : String, number : Int }


type Delivery
    = ToClipboard
    | Download


type Branch
    = ItsOwn
    | New String


type Form
    = Compact
    | Core


type Review
    = Approve
    | RequestChanges


encode : Int -> Request -> E.Value
encode id request =
    let
        ( tag, fields ) =
            case request of
                SignIn token ->
                    ( "SignIn", [ ( "token", E.string token ) ] )

                SignInWithGitHub ->
                    ( "SignInWithGitHub", [] )

                SignOut ->
                    ( "SignOut", [] )

                Forks ->
                    ( "Forks", [] )

                Refs { owner, repo } ->
                    ( "Refs", [ ( "owner", E.string owner ), ( "repo", E.string repo ) ] )

                Pulls ->
                    ( "Pulls", [] )

                Pull pull ->
                    ( "Pull", pullFields pull )

                Copy text ->
                    ( "Copy", [ ( "text", E.string text ) ] )

                About db tabRequest ->
                    aboutTab tabRequest |> Tuple.mapSecond ((::) ( "db", E.string db ))
    in
    E.object (( "id", E.int id ) :: ( "tag", E.string tag ) :: fields)


aboutTab : TabRequest -> ( String, List ( String, E.Value ) )
aboutTab request =
    case request of
        Open (From source) ->
            ( "Open", [ ( "source", encodeSource source ) ] )

        Open (Text text) ->
            ( "Open", [ ( "source", E.object [ ( "kind", E.string "text" ), ( "text", E.string text ) ] ) ] )

        Close ->
            ( "Close", [] )

        Rename to ->
            ( "Rename", [ ( "to", E.string to ) ] )

        Query query ->
            ( "Query", [ ( "query", Query.encode query ) ] )

        Apply edit ->
            ( "Apply", [ ( "edit", Edit.encode edit ) ] )

        Undo ->
            ( "Undo", [] )

        Redo ->
            ( "Redo", [] )

        Changes ->
            ( "Changes", [] )

        Revert { indexes, expected } ->
            ( "Revert", [ ( "indexes", E.list E.int indexes ), ( "expected", E.int expected ) ] )

        Compare other ->
            ( "Compare", otherFields other )

        BringIn { from, dropped, expected } ->
            ( "BringIn", otherFields from ++ [ ( "dropped", E.list E.int dropped ), ( "expected", E.int expected ) ] )

        Example { schema, seed, depth, open } ->
            ( "Example", exampleFields schema seed (E.int depth) open E.null )

        DeliverExample delivery { schema, seed } ->
            ( "Example", exampleFields schema seed E.null [] (encodeDelivery delivery) )

        Definition schema ->
            ( "Definition", [ ( "schema", E.string schema ), ( "deliver", E.null ) ] )

        DeliverDefinition delivery schema ->
            ( "Definition", [ ( "schema", E.string schema ), ( "deliver", encodeDelivery delivery ) ] )

        Export form ->
            ( "Export"
            , case form of
                Compact ->
                    [ ( "form", E.string "sugared" ), ( "filename", E.string "Master-OB-OpenAPI.yaml" ) ]

                Core ->
                    [ ( "form", E.string "core" ), ( "filename", E.string "Master-OB-OpenAPI.core.yaml" ) ]
            )

        Save ItsOwn { message } ->
            ( "Save", [ ( "onto", E.bool True ), ( "message", E.string message ) ] )

        Save (New branch) { message } ->
            ( "Save", [ ( "onto", E.bool False ), ( "branch", E.string branch ), ( "message", E.string message ) ] )

        OpenPull title ->
            ( "OpenPull", [ ( "title", E.string title ) ] )

        Review pull { review, body } ->
            ( "Review"
            , pullFields pull
                ++ [ ( "event"
                     , E.string
                        (case review of
                            Approve ->
                                "APPROVE"

                            RequestChanges ->
                                "REQUEST_CHANGES"
                        )
                     )
                   , ( "body", E.string body )
                   ]
            )

        Merge pull ->
            ( "Merge", pullFields pull )


pullFields : PullNumber -> List ( String, E.Value )
pullFields { repo, number } =
    [ ( "repo", E.string repo ), ( "number", E.int number ) ]


{-| What a workspace is compared with: the open workspace of that name, or else the source, read
for the comparison -}
otherFields : Source -> List ( String, E.Value )
otherFields other =
    [ ( "otherDb", E.string (Route.dbName other) ), ( "source", encodeSource other ) ]


exampleFields : String -> Int -> E.Value -> List (List String) -> E.Value -> List ( String, E.Value )
exampleFields schema seed depth open delivery =
    [ ( "schema", E.string schema )
    , ( "seed", E.int seed )
    , ( "depth", depth )
    , ( "open", E.list (E.list E.string) open )
    , ( "deliver", delivery )
    ]


encodeDelivery : Delivery -> E.Value
encodeDelivery delivery =
    case delivery of
        ToClipboard ->
            E.string "copy"

        Download ->
            E.string "download"


{-| null for a file from disk, which cannot be read again -}
encodeSource : Source -> E.Value
encodeSource source =
    case source of
        Route.Bundled ->
            E.object [ ( "kind", E.string "bundled" ) ]

        Route.Local _ ->
            E.null

        Route.GitHub g ->
            E.object [ ( "kind", E.string "github" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "ref", E.string g.ref ) ]

        Route.Pull g ->
            E.object [ ( "kind", E.string "pull" ), ( "owner", E.string g.owner ), ( "repo", E.string g.repo ), ( "number", E.int g.number ) ]
