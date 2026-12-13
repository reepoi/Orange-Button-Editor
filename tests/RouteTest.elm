module RouteTest exposing (suite)

{-| GitHub workspace URLs read back as the source they name (design doc, Workspace UI,
Navigation), refs with slashes too. -}

import Expect
import Route exposing (Route(..), Source(..), Tab(..))
import Test exposing (Test, describe, test)
import Url


route : String -> Route
route path =
    Url.fromString ("http://localhost" ++ path)
        |> Maybe.map Route.fromUrl
        |> Maybe.withDefault NotFound


params : Route.Params
params =
    { q = "", selected = Nothing, tab = Details, seed = 1, changes = False }


suite : Test
suite =
    describe "GitHub routes"
        [ test "a branch, with the query" <|
            \_ ->
                route "/gh/reepoi/Orange-Button-Taxonomy/tree/main?s=Device&tab=openapi"
                    |> Expect.equal
                        (InWorkspace (GitHub { owner = "reepoi", repo = "Orange-Button-Taxonomy", ref = "main" })
                            { params | selected = Just "Device", tab = OpenApi }
                        )
        , test "a ref with slashes is the rest of the path" <|
            \_ ->
                route "/gh/o/r/tree/feature/units/v2"
                    |> Expect.equal (InWorkspace (GitHub { owner = "o", repo = "r", ref = "feature/units/v2" }) params)
        , test "it writes back the same URL" <|
            \_ ->
                let
                    r =
                        InWorkspace (GitHub { owner = "o", repo = "r", ref = "feature/units" }) { params | q = "kind:element" }
                in
                route (Route.toString r) |> Expect.equal r
        , test "without a ref it names nothing" <|
            \_ -> route "/gh/o/r/tree" |> Expect.equal NotFound
        , test "workspaces of different refs are different databases" <|
            \_ ->
                Route.dbName (GitHub { owner = "o", repo = "r", ref = "a" })
                    |> Expect.notEqual (Route.dbName (GitHub { owner = "o", repo = "r", ref = "b" }))
        ]
