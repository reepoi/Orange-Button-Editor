module GitHubTest exposing (suite)

{-| What a link pasted into the source form names, in the forms GitHub's pages have. -}

import Expect
import GitHub exposing (GitHubLink(..), gitHubLink)
import Test exposing (Test, describe, test)


suite : Test
suite =
    describe "GitHub links"
        (List.map
            (\( link, names ) -> test link <| \_ -> gitHubLink link |> Expect.equal names)
            [ ( "https://github.com/o/r", Just (RepoLink "o" "r" Nothing) )
            , ( "github.com/o/r.git", Just (RepoLink "o" "r" Nothing) )
            , ( "https://github.com/o/r#readme", Just (RepoLink "o" "r" Nothing) )
            , ( "https://github.com/o/r?tab=readme-ov-file#install", Just (RepoLink "o" "r" Nothing) )
            , ( "https://github.com/o/r/tree/feature/units", Just (RepoLink "o" "r" (Just "feature/units")) )
            , ( "https://github.com/o/r/tree/main?tab=readme-ov-file", Just (RepoLink "o" "r" (Just "main")) )
            , ( "https://github.com/o/r/tree/fix%2312/caf%C3%A9", Just (RepoLink "o" "r" (Just "fix#12/café")) )
            , ( "https://github.com/o/r/tree/100%", Just (RepoLink "o" "r" (Just "100%")) )
            , ( "https://github.com/o/r/pull/12", Just (PullLink "o" "r" 12) )
            , ( "https://github.com/o/r/pull/12/files?w=1", Just (PullLink "o" "r" 12) )
            , ( "https://github.com/o/r/pull/12#issuecomment-99", Just (PullLink "o" "r" 12) )
            , ( "https://example.com/o/r", Nothing )
            ]
        )
