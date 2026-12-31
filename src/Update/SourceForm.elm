module Update.SourceForm exposing (update)

{-| Filling in a source form: the start screen's, which opens what it names, and Compare
with's, which compares with it. View.GitHub shows them.
-}

import Browser.Navigation as Nav
import GitHub exposing (GitHubLink(..), defaultBranchOf, gitHubLink, shownSuggestions, sourceSuggestions)
import Model exposing (..)
import Requests exposing (compareWith, loadForks, loadRefs)
import Route exposing (Source(..))


update : FormPlace -> SourceFormMsg -> Model -> ( Model, Cmd Msg )
update place msg model =
    case msg of
        SourceInput field value ->
            let
                f =
                    sourceForm place model
            in
            case gitHubLink value of
                Just (PullLink owner repo number) ->
                    -- a pasted link to a pull request opens it, or compares with it
                    setSourceForm place { f | open = Nothing } model
                        |> useSource place (Pull { owner = owner, repo = repo, number = number })

                Just (RepoLink owner repo ref) ->
                    -- a pasted link fills all three
                    setSourceForm place
                        { f
                            | owner = owner
                            , repo = repo
                            , ref = Maybe.withDefault (defaultBranchOf model.gitHub owner repo |> Maybe.withDefault f.ref) ref
                            , open = Nothing
                            , typed = False
                        }
                        model
                        |> loadRefs owner repo

                Nothing ->
                    ( setSourceForm place (setSourceField field value { f | open = Just field, typed = True, index = 0 }) model, Cmd.none )

        SourceFocus field ->
            let
                f =
                    sourceForm place model
            in
            -- nothing is highlighted on entering, so Enter opens what the fields hold; typing or
            -- an arrow highlights a suggestion
            setSourceForm place { f | open = Just field, typed = False, index = -1 } model
                |> (case field of
                        RefField ->
                            loadRefs f.owner f.repo

                        _ ->
                            loadForks
                   )

        SourceBlur ->
            let
                f =
                    sourceForm place model
            in
            ( setSourceForm place { f | open = Nothing } model, Cmd.none )

        SourceKey field key ->
            let
                f =
                    sourceForm place model

                shown =
                    shownSuggestions model.gitHub f field

                n =
                    List.length shown
            in
            case key of
                "ArrowDown" ->
                    ( setSourceForm place { f | open = Just field, index = modBy (max 1 n) (f.index + 1) } model, Cmd.none )

                "ArrowUp" ->
                    ( setSourceForm place
                        { f
                            | open = Just field
                            , index =
                                if f.index <= 0 then
                                    n - 1

                                else
                                    f.index - 1
                        }
                        model
                    , Cmd.none
                    )

                "Escape" ->
                    ( setSourceForm place { f | open = Nothing } model, Cmd.none )

                "Enter" ->
                    case ( f.index >= 0, List.drop f.index shown |> List.head ) of
                        ( True, Just ( value, _ ) ) ->
                            update place (SourcePick field value) model

                        _ ->
                            update place SourceSubmit model

                _ ->
                    ( model, Cmd.none )

        SourcePick field value ->
            let
                f =
                    setSourceField field value (sourceForm place model)

                -- an owner with one repository, such as a fork, fills it in, and a repository
                -- its default branch
                withRepo =
                    case ( field, sourceSuggestions model.gitHub { f | typed = False } RepoField ) of
                        ( OwnerField, [ ( repo, _ ) ] ) ->
                            { f | repo = repo }

                        _ ->
                            f

                withRef =
                    if field == RefField then
                        withRepo

                    else
                        { withRepo | ref = defaultBranchOf model.gitHub withRepo.owner withRepo.repo |> Maybe.withDefault withRepo.ref }
            in
            setSourceForm place { withRef | open = Nothing, typed = False, index = 0 } model
                |> loadRefs withRef.owner withRef.repo

        SourceSubmit ->
            let
                f =
                    sourceForm place model

                g =
                    { owner = String.trim f.owner, repo = String.trim f.repo, ref = String.trim f.ref }
            in
            if g.owner == "" || g.repo == "" || g.ref == "" then
                case place of
                    CompareForm ->
                        editChanges (\c -> { c | compareError = Just "Fill in the owner, the repository and the ref to compare with." }) model

                    StartForm ->
                        ( { model | error = Just "Fill in the owner, the repository and the ref to open from GitHub." }, Cmd.none )

            else
                setSourceForm place { f | open = Nothing } model |> useSource place (GitHub g)


setSourceField : SourceField -> String -> SourceForm -> SourceForm
setSourceField field value f =
    case field of
        OwnerField ->
            { f | owner = value }

        RepoField ->
            { f | repo = value }

        RefField ->
            { f | ref = value }


{-| What a source form names, opened or compared with. One that is open already is shown where
it was left. -}
useSource : FormPlace -> Source -> Model -> ( Model, Cmd Msg )
useSource place source model =
    case place of
        StartForm ->
            ( { model | error = Nothing }, Nav.pushUrl model.key (tabUrl model source) )

        CompareForm ->
            compareWith (Just source) model
