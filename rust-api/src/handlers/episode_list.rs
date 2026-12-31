// How podcast pages sort and filter episodes, kept with the account so every device opens them the
// same way: a default for all podcasts, and the choice made on one podcast's page, which wins.

use axum::{extract::State, http::HeaderMap, response::Json};
use serde::Deserialize;

use crate::{
    database::EpisodeListChoice,
    error::{AppError, AppResult},
    handlers::{extract_api_key, require_valid_api_key},
    models::{EpisodeListFilter, EpisodeListPreferences, EpisodeListSort},
    AppState,
};

async fn caller(state: &AppState, headers: &HeaderMap) -> AppResult<i32> {
    let api_key = extract_api_key(headers)?;
    require_valid_api_key(state, &api_key).await?;
    state.db_pool.get_user_id_from_api_key(&api_key).await
}

#[derive(Debug, Clone, Copy, Deserialize, utoipa::ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum EpisodeListField {
    Sort,
    Filter,
}

#[derive(Debug, Deserialize, utoipa::ToSchema)]
pub struct SetEpisodeListPreference {
    /// The podcast to choose for; left out, the default for every podcast.
    pub podcast_id: Option<i32>,
    pub field: EpisodeListField,
    /// An `EpisodeListSort` or `EpisodeListFilter`. Null clears it: a podcast then follows the default.
    pub value: Option<String>,
}

#[utoipa::path(
    get,
    path = "/episode_list_preferences",
    tag = "settings",
    summary = "Get how podcast pages sort and filter episodes",
    description = "The calling user's default, null where none was chosen, and the podcasts with a choice of their own.",
    security(("api_key" = [])),
    responses(
        (status = 200, description = "Success", body = EpisodeListPreferences),
        (status = 401, description = "Invalid or missing API key"),
    ),
)]
pub async fn get_episode_list_preferences(
    headers: HeaderMap,
    State(state): State<AppState>,
) -> AppResult<Json<EpisodeListPreferences>> {
    let user_id = caller(&state, &headers).await?;
    Ok(Json(state.db_pool.get_episode_list_preferences(user_id).await?))
}

#[utoipa::path(
    put,
    path = "/episode_list_preferences",
    tag = "settings",
    summary = "Set how podcast pages sort or filter episodes",
    description = "Changes one choice, for one podcast or the default. Returns all of the user's choices.",
    request_body = SetEpisodeListPreference,
    security(("api_key" = [])),
    responses(
        (status = 200, description = "Success", body = EpisodeListPreferences),
        (status = 400, description = "Unknown sort or filter"),
        (status = 401, description = "Invalid or missing API key"),
        (status = 403, description = "Not one of the user's podcasts"),
    ),
)]
pub async fn set_episode_list_preference(
    headers: HeaderMap,
    State(state): State<AppState>,
    Json(request): Json<SetEpisodeListPreference>,
) -> AppResult<Json<EpisodeListPreferences>> {
    let user_id = caller(&state, &headers).await?;
    let unknown = || AppError::bad_request("Unknown sort or filter");
    let value = request.value.as_deref();
    let choice = match request.field {
        EpisodeListField::Sort => {
            EpisodeListChoice::Sort(value.map(|v| EpisodeListSort::from_setting(v).ok_or_else(unknown)).transpose()?)
        }
        EpisodeListField::Filter => {
            EpisodeListChoice::Filter(value.map(|v| EpisodeListFilter::from_setting(v).ok_or_else(unknown)).transpose()?)
        }
    };
    match request.podcast_id {
        Some(podcast_id) => {
            if !state.db_pool.user_has_podcast(user_id, podcast_id).await? {
                return Err(AppError::forbidden("That isn't one of your podcasts"));
            }
            state.db_pool.set_podcast_episode_list(user_id, podcast_id, choice, false).await?;
        }
        None => state.db_pool.set_default_episode_list(user_id, choice, false).await?,
    }
    Ok(Json(state.db_pool.get_episode_list_preferences(user_id).await?))
}

#[utoipa::path(
    post,
    path = "/episode_list_preferences/import",
    tag = "settings",
    summary = "Bring in a device's sort and filter choices",
    description = "For choices a device made before the server kept them. Only fills in what the user hasn't chosen yet, and skips podcasts that aren't theirs. Returns all of the user's choices.",
    request_body = EpisodeListPreferences,
    security(("api_key" = [])),
    responses(
        (status = 200, description = "Success", body = EpisodeListPreferences),
        (status = 401, description = "Invalid or missing API key"),
    ),
)]
pub async fn import_episode_list_preferences(
    headers: HeaderMap,
    State(state): State<AppState>,
    Json(device): Json<EpisodeListPreferences>,
) -> AppResult<Json<EpisodeListPreferences>> {
    let user_id = caller(&state, &headers).await?;
    let db = &state.db_pool;
    if device.default_sort.is_some() {
        db.set_default_episode_list(user_id, EpisodeListChoice::Sort(device.default_sort), true).await?;
    }
    if device.default_filter.is_some() {
        db.set_default_episode_list(user_id, EpisodeListChoice::Filter(device.default_filter), true).await?;
    }
    for podcast in device.podcasts {
        if podcast.sort.is_some() {
            db.set_podcast_episode_list(user_id, podcast.podcast_id, EpisodeListChoice::Sort(podcast.sort), true).await?;
        }
        if podcast.filter.is_some() {
            db.set_podcast_episode_list(user_id, podcast.podcast_id, EpisodeListChoice::Filter(podcast.filter), true).await?;
        }
    }
    Ok(Json(db.get_episode_list_preferences(user_id).await?))
}
