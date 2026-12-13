module Route exposing (Params, Route(..), Source(..), Tab(..), dbName, fromUrl, toString)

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


{-| Where a workspace's file came from. GitHub sources come with sign-in; until then the
file bundled with the app stands in for main.
-}
type Source
    = Bundled
    | Local Int


type Tab
    = Details
    | UsedBy
    | Example
    | OpenApi


type alias Params =
    { q : String
    , selected : Maybe String
    , tab : Tab
    , seed : Int
    , changes : Bool
    }


dbName : Source -> String
dbName source =
    case source of
        Bundled ->
            "bundled"

        Local n ->
            "local-" ++ String.fromInt n


tabs : List ( String, Tab )
tabs =
    [ ( "details", Details ), ( "used-by", UsedBy ), ( "example", Example ), ( "openapi", OpenApi ) ]


params : Query.Parser Params
params =
    Query.map5 Params
        (Query.map (Maybe.withDefault "") (Query.string "q"))
        (Query.string "s")
        (Query.map (Maybe.withDefault Details) (Query.enum "tab" (Dict.fromList tabs)))
        (Query.map (Maybe.withDefault 1) (Query.int "seed"))
        (Query.map ((==) (Just "changes")) (Query.string "view"))


fromUrl : Url -> Route
fromUrl url =
    Parser.parse
        (Parser.oneOf
            [ Parser.map Home Parser.top
            , Parser.map (InWorkspace Bundled) (Parser.s "bundled" <?> params)
            , Parser.map (\n p -> InWorkspace (Local n) p) (Parser.s "local" </> Parser.int <?> params)
            ]
        )
        url
        |> Maybe.withDefault NotFound


toString : Route -> String
toString route =
    case route of
        Home ->
            "/"

        NotFound ->
            "/"

        InWorkspace source p ->
            let
                path =
                    case source of
                        Bundled ->
                            [ "bundled" ]

                        Local n ->
                            [ "local", String.fromInt n ]

                tabName =
                    tabs |> List.filter (\( _, t ) -> t == p.tab) |> List.map Tuple.first |> List.head
            in
            Builder.absolute path
                (List.filterMap identity
                    [ if p.q == "" then Nothing else Just (Builder.string "q" p.q)
                    , Maybe.map (Builder.string "s") p.selected
                    , if p.tab == Details then Nothing else Maybe.map (Builder.string "tab") tabName
                    , if p.seed == 1 then Nothing else Just (Builder.int "seed" p.seed)
                    , if p.changes then Just (Builder.string "view" "changes") else Nothing
                    ]
                )
