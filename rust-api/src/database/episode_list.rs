//! How podcast pages sort and filter episodes: the user's default, and a podcast's own choice.

use super::*;
use crate::models::{EpisodeListFilter, EpisodeListPreferences, EpisodeListSort, PodcastEpisodeList};

/// One of the two choices, with a value or `None` to clear it.
#[derive(Debug, Clone, Copy)]
pub enum EpisodeListChoice {
    Sort(Option<EpisodeListSort>),
    Filter(Option<EpisodeListFilter>),
}

impl EpisodeListChoice {
    fn value(self) -> Option<&'static str> {
        match self {
            Self::Sort(sort) => sort.map(EpisodeListSort::as_setting),
            Self::Filter(filter) => filter.map(EpisodeListFilter::as_setting),
        }
    }

    fn default_column(self) -> &'static str {
        match self {
            Self::Sort(_) => "DefaultEpisodeSort",
            Self::Filter(_) => "DefaultEpisodeFilter",
        }
    }

    fn podcast_column(self) -> &'static str {
        match self {
            Self::Sort(_) => "EpisodeSort",
            Self::Filter(_) => "EpisodeFilter",
        }
    }
}

impl DatabasePool {
    pub async fn get_episode_list_preferences(&self, user_id: i32) -> AppResult<EpisodeListPreferences> {
        type Pair = (Option<String>, Option<String>);
        let (default, podcasts): (Option<Pair>, Vec<(i32, Option<String>, Option<String>)>) = dialect_match!(self, {
            pg(pool) => (
                q::query_as(r#"SELECT defaultepisodesort, defaultepisodefilter FROM "UserSettings" WHERE userid = $1"#)
                    .bind(user_id)
                    .fetch_optional(pool)
                    .await?,
                q::query_as(r#"SELECT podcastid, episodesort, episodefilter FROM "Podcasts"
                               WHERE userid = $1 AND (episodesort IS NOT NULL OR episodefilter IS NOT NULL)
                               ORDER BY podcastid"#)
                    .bind(user_id)
                    .fetch_all(pool)
                    .await?,
            ),
            mysql(pool) => (
                sqlx::query_as("SELECT DefaultEpisodeSort, DefaultEpisodeFilter FROM UserSettings WHERE UserID = ?")
                    .bind(user_id)
                    .fetch_optional(pool)
                    .await?,
                sqlx::query_as("SELECT PodcastID, EpisodeSort, EpisodeFilter FROM Podcasts
                                WHERE UserID = ? AND (EpisodeSort IS NOT NULL OR EpisodeFilter IS NOT NULL)
                                ORDER BY PodcastID")
                    .bind(user_id)
                    .fetch_all(pool)
                    .await?,
            ),
        });
        let sort = |value: Option<String>| value.as_deref().and_then(EpisodeListSort::from_setting);
        let filter = |value: Option<String>| value.as_deref().and_then(EpisodeListFilter::from_setting);
        let (default_sort, default_filter) = default.unwrap_or_default();
        Ok(EpisodeListPreferences {
            default_sort: sort(default_sort),
            default_filter: filter(default_filter),
            podcasts: podcasts
                .into_iter()
                .map(|(podcast_id, s, f)| PodcastEpisodeList { podcast_id, sort: sort(s), filter: filter(f) })
                .collect(),
        })
    }

    /// Set the user's default. With `only_if_unset`, one that was chosen before stays.
    pub async fn set_default_episode_list(&self, user_id: i32, choice: EpisodeListChoice, only_if_unset: bool) -> AppResult<()> {
        let column = choice.default_column();
        dialect_match!(self, {
            pg(pool) => {
                let new = if only_if_unset { format!(r#"COALESCE("UserSettings".{column}, EXCLUDED.{column})"#) } else { format!("EXCLUDED.{column}") };
                q::query(sqlx::AssertSqlSafe(format!(
                    r#"INSERT INTO "UserSettings" (userid, {column}, theme) VALUES ($1, $2, 'Nordic')
                       ON CONFLICT (userid) DO UPDATE SET {column} = {new}"#
                )))
                .bind(user_id)
                .bind(choice.value())
                .execute(pool)
                .await?;
            },
            mysql(pool) => {
                let new = if only_if_unset { format!("COALESCE({column}, VALUES({column}))") } else { format!("VALUES({column})") };
                sqlx::query(sqlx::AssertSqlSafe(format!(
                    "INSERT INTO UserSettings (UserID, {column}, Theme) VALUES (?, ?, 'Nordic')
                     ON DUPLICATE KEY UPDATE {column} = {new}"
                )))
                .bind(user_id)
                .bind(choice.value())
                .execute(pool)
                .await?;
            },
        });
        Ok(())
    }

    /// Set a podcast's own choice, or clear it so the podcast follows the default. Does nothing to
    /// another user's podcast. With `only_if_unset`, one that was chosen before stays.
    pub async fn set_podcast_episode_list(
        &self,
        user_id: i32,
        podcast_id: i32,
        choice: EpisodeListChoice,
        only_if_unset: bool,
    ) -> AppResult<()> {
        let column = choice.podcast_column();
        let unset = if only_if_unset { format!(" AND {column} IS NULL") } else { String::new() };
        dialect_match!(self, {
            pg(pool) => {
                q::query(sqlx::AssertSqlSafe(format!(
                    r#"UPDATE "Podcasts" SET {column} = $1 WHERE podcastid = $2 AND userid = $3{unset}"#
                )))
                .bind(choice.value())
                .bind(podcast_id)
                .bind(user_id)
                .execute(pool)
                .await?;
            },
            mysql(pool) => {
                sqlx::query(sqlx::AssertSqlSafe(format!(
                    "UPDATE Podcasts SET {column} = ? WHERE PodcastID = ? AND UserID = ?{unset}"
                )))
                .bind(choice.value())
                .bind(podcast_id)
                .bind(user_id)
                .execute(pool)
                .await?;
            },
        });
        Ok(())
    }

    pub async fn user_has_podcast(&self, user_id: i32, podcast_id: i32) -> AppResult<bool> {
        let found: Option<i32> = dialect_match!(self, {
            pg(pool) => q::query_scalar(r#"SELECT podcastid FROM "Podcasts" WHERE podcastid = $1 AND userid = $2"#)
                .bind(podcast_id)
                .bind(user_id)
                .fetch_optional(pool)
                .await?,
            mysql(pool) => sqlx::query_scalar("SELECT PodcastID FROM Podcasts WHERE PodcastID = ? AND UserID = ?")
                .bind(podcast_id)
                .bind(user_id)
                .fetch_optional(pool)
                .await?,
        });
        Ok(found.is_some())
    }
}
