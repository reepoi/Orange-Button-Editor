module Route exposing (Params, Route(..), SchemaTab(..), Source(..), dbName, fromUrl, sourcePath, toString)

{-| The URL holds the workspace, the search, the selected schema and the tab, so back and
forward restore all four (design doc, Workspace UI, Navigation). The seed of the Example tab
is in it too, so a link shows the same example.
-}

import Dict
import Url exposing (Url)
import Url.Builder as Builder
import Url.Parser as Parser exposing ((</>), (<?>))
import Url.Parser.Query as Query


type Route
    = Home
    | InWorkspace Source Params
    | NotFound


{-| Where a workspace's file came from: the file bundled with the app, a file read from disk,
a branch, tag or commit of a GitHub repository, or a pull request's head (design doc,
Workspace UI, Navigation)
-}
type Source
    = Bundled
    | Local Int
    | GitHub { owner : String, repo : String, ref : String }
    | Pull { owner : String, repo : String, number : Int }


{-| What the right panel shows of the selected schema -}
type SchemaTab
    = Details
    | UsedBy
    | Example
    | OpenApi


type alias Params =
    { q : String
    , selected : Maybe String
    , tab : SchemaTab
    , seed : Int
    , changes : Bool
    , compare : Maybe Source
    }


dbName : Source -> String
dbName source =
    case source of
        Bundled ->
            "bundled"

        Local n ->
            "local-" ++ String.fromInt n

        GitHub g ->
            "gh:" ++ g.owner ++ "/" ++ g.repo ++ "@" ++ g.ref

        Pull g ->
            "gh:" ++ g.owner ++ "/" ++ g.repo ++ "#" ++ String.fromInt g.number


tabs : List ( String, SchemaTab )
tabs =
    [ ( "details", Details ), ( "used-by", UsedBy ), ( "example", Example ), ( "openapi", OpenApi ) ]


params : Query.Parser Params
params =
    Query.map6 Params
        (Query.map (Maybe.withDefault "") (Query.string "q"))
        (Query.string "s")
        (Query.map (Maybe.withDefault Details) (Query.enum "tab" (Dict.fromList tabs)))
        (Query.map (Maybe.withDefault 1) (Query.int "seed"))
        (Query.map ((==) (Just "changes")) (Query.string "view"))
        (Query.map (Maybe.andThen sourceFromPath) (Query.string "compare"))


fromUrl : Url -> Route
fromUrl url =
    case gitHubSource url.path of
        Just source ->
            -- the ref can hold slashes (feature/x), which Url.Parser cannot match, so only the
            -- query is parsed by it
            Parser.parse (Parser.map (InWorkspace source) (Parser.top <?> params)) { url | path = "/" }
                |> Maybe.withDefault NotFound

        Nothing ->
            Parser.parse
                (Parser.oneOf
                    [ Parser.map Home Parser.top
                    , Parser.map (InWorkspace Bundled) (Parser.s "bundled" <?> params)
                    , Parser.map (\n p -> InWorkspace (Local n) p) (Parser.s "local" </> Parser.int <?> params)
                    ]
                )
                url
                |> Maybe.withDefault NotFound


{-| A source from the path of its workspace, as the compare parameter holds it -}
sourceFromPath : String -> Maybe Source
sourceFromPath path =
    case gitHubSource path of
        Just source ->
            Just source

        Nothing ->
            case List.filter ((/=) "") (String.split "/" path) of
                [ "bundled" ] ->
                    Just Bundled

                [ "local", n ] ->
                    Maybe.map Local (String.toInt n)

                _ ->
                    Nothing


{-| /gh/{owner}/{repo}/tree/{ref}, where the ref is the rest of the path, and
/gh/{owner}/{repo}/pull/{n} -}
gitHubSource : String -> Maybe Source
gitHubSource path =
    case List.filter ((/=) "") (String.split "/" path) of
        [ "gh", owner, repo, "pull", n ] ->
            Maybe.map3 (\o r num -> Pull { owner = o, repo = r, number = num })
                (Url.percentDecode owner)
                (Url.percentDecode repo)
                (String.toInt n)

        "gh" :: owner :: repo :: "tree" :: (_ :: _ as ref) ->
            Maybe.map3 (\o r f -> GitHub { owner = o, repo = r, ref = f })
                (Url.percentDecode owner)
                (Url.percentDecode repo)
                (Url.percentDecode (String.join "/" ref))

        _ ->
            Nothing


toString : Route -> String
toString route =
    case route of
        Home ->
            "/"

        NotFound ->
            "/"

        InWorkspace source p ->
            let
                tabName =
                    tabs |> List.filter (\( _, t ) -> t == p.tab) |> List.map Tuple.first |> List.head
            in
            Builder.absolute (pathOf source)
                (List.filterMap identity
                    [ if p.q == "" then Nothing else Just (Builder.string "q" p.q)
                    , Maybe.map (Builder.string "s") p.selected
                    , if p.tab == Details then Nothing else Maybe.map (Builder.string "tab") tabName
                    , if p.seed == 1 then Nothing else Just (Builder.int "seed" p.seed)
                    , if p.changes then Just (Builder.string "view" "changes") else Nothing
                    , Maybe.map (Builder.string "compare" << sourcePath) p.compare
                    ]
                )


pathOf : Source -> List String
pathOf source =
    case source of
        Bundled ->
            [ "bundled" ]

        Local n ->
            [ "local", String.fromInt n ]

        GitHub g ->
            [ "gh", g.owner, g.repo, "tree" ] ++ String.split "/" g.ref

        Pull g ->
            [ "gh", g.owner, g.repo, "pull", String.fromInt g.number ]


{-| The path of a source's workspace: /gh/o/r/tree/main -}
sourcePath : Source -> String
sourcePath source =
    Builder.absolute (pathOf source) []
