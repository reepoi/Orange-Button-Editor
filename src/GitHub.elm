module GitHub exposing
    ( GitHubLink(..)
    , defaultBranchOf
    , gitHubLink
    , gitHubTitle
    , shownSuggestions
    , sourceSuggestions
    , sourceTitle
    , taxonomyOwnerAndName
    )

{-| The source form's choices, and GitHub links and titles.
-}

import Dict
import Model exposing (..)
import Route exposing (Source(..))
import Set
import Url


taxonomyOwnerAndName : GitHubInfo -> ( String, String )
taxonomyOwnerAndName gitHub =
    case String.split "/" gitHub.taxonomyRepo of
        [ owner, repo ] ->
            ( owner, repo )

        _ ->
            ( gitHub.taxonomyRepo, "" )


{-| A fork's default branch, from the list of forks; main for the taxonomy repository -}
defaultBranchOf : GitHubInfo -> String -> String -> Maybe String
defaultBranchOf gitHub owner repo =
    let
        same a b =
            String.toLower a == String.toLower b
    in
    if same (owner ++ "/" ++ repo) gitHub.taxonomyRepo then
        Dict.get (owner ++ "/" ++ repo) gitHub.refs |> Maybe.andThen (.branches >> List.head) |> Maybe.withDefault "main" |> Just

    else
        Maybe.withDefault [] gitHub.forks
            |> List.filter (\fk -> same fk.owner owner && same fk.repo repo)
            |> List.head
            |> Maybe.map .defaultBranch


{-| What a field suggests, with a note on each: for the owner, the taxonomy repository's
owner, the person signed in and the owners of its forks; for the repository, the taxonomy
repository or the owner's fork of it; for the ref, the repository's branches, its default
first, then its tags. Once the person types, only the ones holding what they typed. -}
sourceSuggestions : GitHubInfo -> SourceForm -> SourceField -> List ( String, String )
sourceSuggestions gitHub f field =
    let
        ( taxoOwner, taxoName ) =
            taxonomyOwnerAndName gitHub

        same a b =
            String.toLower a == String.toLower b

        forks =
            Maybe.withDefault [] gitHub.forks

        all =
            case field of
                OwnerField ->
                    ([ ( taxoOwner, "the taxonomy repository" ) ]
                        ++ (case gitHub.user of
                                Just user ->
                                    [ ( user.login, "you" ) ]

                                Nothing ->
                                    []
                           )
                        ++ List.map (\fk -> ( fk.owner, "has a fork" )) forks
                    )
                        |> uniqueBy (Tuple.first >> String.toLower)

                RepoField ->
                    (if same f.owner taxoOwner then
                        [ ( taxoName, "the taxonomy repository" ) ]

                     else
                        []
                    )
                        ++ (forks |> List.filter (\fk -> same fk.owner f.owner) |> List.map (\fk -> ( fk.repo, "fork of " ++ gitHub.taxonomyRepo )))

                RefField ->
                    case Dict.get (String.trim f.owner ++ "/" ++ String.trim f.repo) gitHub.refs of
                        Just r ->
                            List.indexedMap
                                (\i b ->
                                    ( b
                                    , if i == 0 then
                                        "default branch"

                                      else
                                        "branch"
                                    )
                                )
                                r.branches
                                ++ List.map (\t -> ( t, "tag" )) r.tags

                        Nothing ->
                            []

        typedText =
            String.toLower (String.trim (sourceFieldValue field f))
    in
    if f.typed then
        List.filter (\( v, _ ) -> String.contains typedText (String.toLower v)) all

    else
        all


{-| The suggestions a field's dropdown shows: none while it does not have the focus, and none
once what was typed is the one thing it suggests -}
shownSuggestions : GitHubInfo -> SourceForm -> SourceField -> List ( String, String )
shownSuggestions gitHub f field =
    let
        all =
            sourceSuggestions gitHub f field |> List.take 50
    in
    if f.open /= Just field || (f.typed && List.map Tuple.first all == [ String.trim (sourceFieldValue field f) ]) then
        []

    else
        all


sourceFieldValue : SourceField -> SourceForm -> String
sourceFieldValue field f =
    case field of
        OwnerField ->
            f.owner

        RepoField ->
            f.repo

        RefField ->
            f.ref


uniqueBy : (a -> comparable) -> List a -> List a
uniqueBy key xs =
    List.foldl
        (\x ( seen, out ) ->
            if Set.member (key x) seen then
                ( seen, out )

            else
                ( Set.insert (key x) seen, x :: out )
        )
        ( Set.empty, [] )
        xs
        |> Tuple.second
        |> List.reverse


{-| What a link to GitHub names, as people share branches and pull requests:
https://github.com/{owner}/{repo}, with /tree/{ref} or not, or /pull/{n}. What follows a ? or #
is about the page, and a name's own are written %3F and %23. -}
type GitHubLink
    = RepoLink String String (Maybe String)
    | PullLink String String Int


gitHubLink : String -> Maybe GitHubLink
gitHubLink text =
    let
        bare =
            String.trim text
                |> dropPrefix "https://"
                |> dropPrefix "http://"
                |> dropPrefix "www."
                |> upTo "?"
                |> upTo "#"

        decoded part =
            Url.percentDecode part |> Maybe.withDefault part
    in
    if String.startsWith "github.com/" bare then
        case String.dropLeft (String.length "github.com/") bare |> String.split "/" |> List.filter ((/=) "") |> List.map decoded of
            owner :: repo :: rest ->
                let
                    name =
                        if String.endsWith ".git" repo then
                            String.dropRight 4 repo

                        else
                            repo
                in
                case rest of
                    "tree" :: (_ :: _ as ref) ->
                        Just (RepoLink owner name (Just (String.join "/" ref)))

                    "pull" :: n :: _ ->
                        case String.toInt n of
                            Just number ->
                                Just (PullLink owner name number)

                            Nothing ->
                                Just (RepoLink owner name Nothing)

                    _ ->
                        Just (RepoLink owner name Nothing)

            _ ->
                Nothing

    else
        Nothing


upTo : String -> String -> String
upTo mark s =
    String.split mark s |> List.head |> Maybe.withDefault s


dropPrefix : String -> String -> String
dropPrefix prefix s =
    if String.startsWith prefix s then
        String.dropLeft (String.length prefix) s

    else
        s


{-| A workspace's title in its tab: main, or owner:branch for a fork (design doc, Workspaces) -}
gitHubTitle : GitHubInfo -> { owner : String, repo : String, ref : String } -> String
gitHubTitle gitHub g =
    if g.owner ++ "/" ++ g.repo == gitHub.taxonomyRepo then
        g.ref

    else if Just g.repo == List.head (List.drop 1 (String.split "/" gitHub.taxonomyRepo)) then
        g.owner ++ ":" ++ g.ref

    else
        g.owner ++ "/" ++ g.repo ++ ":" ++ g.ref


sourceTitle : GitHubInfo -> Source -> String
sourceTitle gitHub source =
    case source of
        GitHub g ->
            gitHubTitle gitHub g

        Pull g ->
            (if g.owner ++ "/" ++ g.repo == gitHub.taxonomyRepo then
                ""

             else
                g.owner ++ "/" ++ g.repo
            )
                ++ "#"
                ++ String.fromInt g.number

        Bundled ->
            "Master-OB-OpenAPI.yaml"

        _ ->
            ""
