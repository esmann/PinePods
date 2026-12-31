//! How podcast pages sort and filter episodes, kept with the account so every device opens them the
//! same way: a default for all podcasts, and the choice made on one podcast's page, which wins.

use crate::components::context::AppState;
use crate::components::gen_funcs::set_filter_preference;
use crate::components::labels::use_signed_in;
use crate::requests::setting_reqs::{call_get_episode_lists, call_import_episode_lists, call_set_episode_list};
use anyhow::Error;
use gloo_events::EventListener;
use serde::{Deserialize, Serialize};
use std::cell::{Cell, RefCell};
use wasm_bindgen_futures::spawn_local;
use yew::prelude::*;
use yewdux::prelude::*;

pub const DEFAULT_SORT: &str = "newest";
pub const DEFAULT_FILTER: &str = "all";

/// Null means not chosen.
#[derive(Serialize, Deserialize, Debug, Clone, Default, PartialEq)]
pub struct EpisodeLists {
    pub default_sort: Option<String>,
    pub default_filter: Option<String>,
    #[serde(default)]
    pub podcasts: Vec<PodcastEpisodeList>,
}

#[derive(Serialize, Deserialize, Debug, Clone, Default, PartialEq)]
pub struct PodcastEpisodeList {
    pub podcast_id: i32,
    pub sort: Option<String>,
    pub filter: Option<String>,
}

#[derive(Serialize, Debug, Clone, Copy, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Field {
    Sort,
    Filter,
}

impl EpisodeLists {
    pub fn default_for(&self, field: Field) -> &str {
        match field {
            Field::Sort => self.default_sort.as_deref().unwrap_or(DEFAULT_SORT),
            Field::Filter => self.default_filter.as_deref().unwrap_or(DEFAULT_FILTER),
        }
    }

    /// What a podcast's page opens with.
    pub fn for_podcast(&self, podcast_id: i32, field: Field) -> &str {
        self.podcasts
            .iter()
            .find(|p| p.podcast_id == podcast_id)
            .and_then(|p| match field {
                Field::Sort => p.sort.as_deref(),
                Field::Filter => p.filter.as_deref(),
            })
            .unwrap_or_else(|| self.default_for(field))
    }

    fn set(&mut self, podcast_id: Option<i32>, field: Field, value: Option<String>) {
        let Some(podcast_id) = podcast_id else {
            match field {
                Field::Sort => self.default_sort = value,
                Field::Filter => self.default_filter = value,
            }
            return;
        };
        if !self.podcasts.iter().any(|p| p.podcast_id == podcast_id) {
            self.podcasts.push(PodcastEpisodeList { podcast_id, ..Default::default() });
        }
        if let Some(podcast) = self.podcasts.iter_mut().find(|p| p.podcast_id == podcast_id) {
            match field {
                Field::Sort => podcast.sort = value,
                Field::Filter => podcast.filter = value,
            }
        }
    }
}

/// The filter button that goes from every episode to only the finished ones to only the others.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CompletedFilter {
    ShowAll,
    ShowOnly,
    Hide,
}

/// The finished and in progress buttons for a filter.
pub fn filter_buttons(filter: &str) -> (CompletedFilter, bool) {
    match filter {
        "unplayed" => (CompletedFilter::Hide, false),
        "played" => (CompletedFilter::ShowOnly, false),
        "in_progress" => (CompletedFilter::ShowAll, true),
        _ => (CompletedFilter::ShowAll, false),
    }
}

/// The filter the buttons stand for. In progress goes before the other.
pub fn filter_from_buttons(completed: CompletedFilter, in_progress: bool) -> &'static str {
    match completed {
        _ if in_progress => "in_progress",
        CompletedFilter::Hide => "unplayed",
        CompletedFilter::ShowOnly => "played",
        CompletedFilter::ShowAll => "all",
    }
}

/// A choice this browser kept before the server did, as `(podcast, field, value)`. Newest first and
/// every episode were the fixed defaults then, so they don't count as a choice.
pub fn old_choice(key: &str, value: &str) -> Option<(i32, Field, &'static str)> {
    let name = key.strip_prefix("podcast_")?.strip_suffix("_sort_preference")?;
    let (id, field) = match name.strip_suffix("_completed_filter") {
        Some(id) => (id, Field::Filter),
        None => (name, Field::Sort),
    };
    let value = match (field, value) {
        (Field::Sort, "oldest") => "oldest",
        (Field::Sort, "shortest") => "shortest",
        (Field::Sort, "longest") => "longest",
        (Field::Sort, "title_az") => "title_az",
        (Field::Sort, "title_za") => "title_za",
        (Field::Filter, "show_only") => "played",
        (Field::Filter, "hide") => "unplayed",
        (Field::Filter, "in_progress") => "in_progress",
        _ => return None,
    };
    Some((id.parse().ok().filter(|id| *id > 0)?, field, value))
}

fn storage() -> Option<web_sys::Storage> {
    web_sys::window()?.local_storage().ok().flatten()
}

/// What this browser kept before the server did.
fn old_choices() -> EpisodeLists {
    let mut lists = EpisodeLists::default();
    let Some(storage) = storage() else { return lists };
    for i in 0..storage.length().unwrap_or(0) {
        let Ok(Some(key)) = storage.key(i) else { continue };
        let Ok(Some(value)) = storage.get_item(&key) else { continue };
        if let Some((podcast_id, field, value)) = old_choice(&key, &value) {
            lists.set(Some(podcast_id), field, Some(value.to_string()));
        }
    }
    lists
}

/// Keep a choice in this browser, for a server that doesn't.
fn keep_here(podcast_id: i32, field: Field, value: &str) {
    match field {
        Field::Sort => set_filter_preference(&format!("podcast_{podcast_id}"), value),
        Field::Filter => {
            let value = match value {
                "played" => "show_only",
                "unplayed" => "hide",
                "in_progress" => "in_progress",
                _ => "show_all",
            };
            set_filter_preference(&format!("podcast_{podcast_id}_completed_filter"), value);
        }
    }
}

#[derive(Clone)]
struct Loaded {
    account: (String, i32),
    lists: EpisodeLists,
    /// An older server, which the desktop app can be used with.
    unsupported: bool,
}

thread_local! {
    static LOADED: RefCell<Option<Loaded>> = const { RefCell::new(None) };
    // An answer from before the latest change must not undo it.
    static CHANGES: Cell<u32> = const { Cell::new(0) };
}

fn creds() -> Option<(String, String, i32)> {
    let state = Dispatch::<AppState>::global().get();
    let auth = state.auth_details.as_ref()?;
    Some((auth.server_name.clone(), auth.api_key.clone()?, state.user_details.as_ref()?.UserID))
}

fn cached(account: &(String, i32)) -> Option<Loaded> {
    LOADED.with(|l| l.borrow().clone()).filter(|l| l.account == *account)
}

/// Ask the server, after giving it what this browser kept once.
async fn refresh() -> EpisodeLists {
    let Some((server, api_key, user_id)) = creds() else { return EpisodeLists::default() };
    let account = (server.clone(), user_id);
    let changes = CHANGES.with(Cell::get);
    let imported = format!("episode_list_imported|{server}|{user_id}");
    let first = storage().is_some_and(|s| s.get_item(&imported).ok().flatten().is_none());
    let old = if first { old_choices() } else { EpisodeLists::default() };
    let found = if old.podcasts.is_empty() {
        call_get_episode_lists(&server, &api_key).await
    } else {
        call_import_episode_lists(&server, &api_key, &old).await
    };
    let loaded = match found {
        Ok(Some(lists)) => {
            if let Some(storage) = storage().filter(|_| first) {
                let _ = storage.set_item(&imported, "1");
            }
            Loaded { account: account.clone(), lists, unsupported: false }
        }
        Ok(None) => Loaded { account: account.clone(), lists: old_choices(), unsupported: true },
        Err(e) => {
            log::error!("Failed to load the episode order and filter: {e}");
            return cached(&account).map(|l| l.lists).unwrap_or_default();
        }
    };
    if changes == CHANGES.with(Cell::get) {
        LOADED.with(|l| *l.borrow_mut() = Some(loaded.clone()));
        return loaded.lists;
    }
    cached(&account).map_or(loaded.lists, |l| l.lists)
}

/// The account's choices, from the server the first time.
pub async fn episode_lists() -> EpisodeLists {
    let Some((server, _, user_id)) = creds() else { return EpisodeLists::default() };
    match cached(&(server, user_id)) {
        Some(loaded) => loaded.lists,
        None => refresh().await,
    }
}

/// Save one choice; without a podcast, the default. A podcast given the default follows it again.
pub async fn choose(podcast_id: Option<i32>, field: Field, value: String) -> Result<(), Error> {
    let Some((server, api_key, user_id)) = creds() else { return Ok(()) };
    let lists = episode_lists().await;
    let stored = Some(value.clone()).filter(|v| podcast_id.is_none() || v != lists.default_for(field));
    CHANGES.with(|c| c.set(c.get() + 1));
    let account = (server.clone(), user_id);
    let mut unsupported = false;
    LOADED.with(|l| {
        if let Some(loaded) = l.borrow_mut().as_mut().filter(|l| l.account == account) {
            loaded.lists.set(podcast_id, field, stored.clone());
            unsupported = loaded.unsupported;
        }
    });
    if unsupported {
        let Some(podcast_id) = podcast_id else {
            return Err(Error::msg("This server doesn't keep the episode order and filter yet"));
        };
        keep_here(podcast_id, field, &value);
        return Ok(());
    }
    let saved = call_set_episode_list(&server, &api_key, podcast_id, field, stored).await;
    if saved.is_err() {
        // Not saved, so don't open the page with it next time.
        spawn_local(async {
            refresh().await;
        });
    }
    saved
}

/// Loads the choices after signing in and when the user comes back to the page, as they may have
/// changed on another device. Mounted once.
#[function_component(EpisodeListLoader)]
pub fn episode_list_loader() -> Html {
    let signed_in = use_signed_in();
    use_effect_with(signed_in, |signed_in| {
        let listener = web_sys::window().and_then(|w| w.document()).filter(|_| signed_in.is_some()).map(|document| {
            spawn_local(async {
                refresh().await;
            });
            EventListener::new(&document.clone(), "visibilitychange", move |_| {
                if js_sys::Reflect::get(&document, &"hidden".into()).is_ok_and(|hidden| hidden.is_falsy()) {
                    spawn_local(async {
                        refresh().await;
                    });
                }
            })
        });
        move || drop(listener)
    });
    html! {}
}
