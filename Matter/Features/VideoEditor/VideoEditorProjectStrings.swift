//
//  VideoEditorProjectStrings.swift
//  Matter
//
//  Strings for video projects and the Sounds lane. Kept beside the feature
//  (keys share the "video-editor." prefix, so they resolve from the
//  VideoEditor table like the rest of the editor).
//

import Foundation

extension L10n {
  nonisolated enum VideoProject {
    // MARK: Lanes

    static let soundsLaneHint = string(
      "video-editor.project.sounds-lane-hint",
      defaultValue: "Sounds: click one to change it, drag it to move it in time",
      comment: "Tooltip for the video project's Sounds lane"
    )
    static let musicLaneHint = string(
      "video-editor.project.music-lane-hint",
      defaultValue: "Music: click to change its volume and fades",
      comment: "Tooltip for the video project's Music lane"
    )

    // MARK: Sound inspector

    static let play = string("video-editor.project.play", defaultValue: "Play", comment: "Play one sound")
    static let editSound = string("video-editor.project.edit-sound", defaultValue: "Edit Sound…", comment: "Open the sound inspector")
    static let mute = string("video-editor.project.mute", defaultValue: "Mute", comment: "Mute one sound")
    static let unmute = string("video-editor.project.unmute", defaultValue: "Unmute", comment: "Unmute one sound")
    static let reset = string("video-editor.project.reset", defaultValue: "Reset", comment: "Return a sound to how it was imported")
    static let resetHint = string(
      "video-editor.project.reset-hint",
      defaultValue: "Back to the recorded sound and volume (its place is kept)",
      comment: "Tooltip for Reset in the sound inspector"
    )
    static let deleteSound = string("video-editor.project.delete-sound", defaultValue: "Delete Sound", comment: "Remove a sound from the project")
    static let soundRemoved = string("video-editor.project.sound-removed", defaultValue: "This sound was removed.", comment: "Inspector shown for a sound that no longer exists")
    static let volume = string("video-editor.project.volume", defaultValue: "Volume", comment: "Sound volume slider")
    static let fadeIn = string("video-editor.project.fade-in", defaultValue: "Fade in", comment: "Music fade-in slider")
    static let fadeOut = string("video-editor.project.fade-out", defaultValue: "Fade out", comment: "Music fade-out slider")
    static let preset = string("video-editor.project.preset", defaultValue: "Preset", comment: "Caption over the Sound Studio presets")
    static let mix = string("video-editor.project.mix", defaultValue: "Mix", comment: "Caption over the Sound Studio mix sliders")
    static let rendering = string("video-editor.project.rendering", defaultValue: "Making the sound…", comment: "A preset is being rendered")
    static let pitch = string("video-editor.project.pitch", defaultValue: "Pitch", comment: "Mix slider")
    static let length = string("video-editor.project.length", defaultValue: "Length", comment: "Mix slider")
    static let brightness = string("video-editor.project.brightness", defaultValue: "Brightness", comment: "Mix slider")
    static let body = string("video-editor.project.body", defaultValue: "Body", comment: "Mix slider")
    static let space = string("video-editor.project.space", defaultValue: "Space", comment: "Mix slider")
    static let punch = string("video-editor.project.punch", defaultValue: "Punch", comment: "Mix slider")
    static let timbre = string("video-editor.project.timbre", defaultValue: "Timbre", comment: "Mix slider")
    static let applyToAllHint = string(
      "video-editor.project.apply-to-all-hint",
      defaultValue: "Give every sound of this kind this volume, mute and preset",
      comment: "Tooltip for Apply to all sounds of a kind"
    )

    static func applyToAll(kind: String, count: Int) -> String {
      format(
        "video-editor.project.apply-to-all",
        defaultValue: "Apply to All %d “%@” Sounds",
        comment: "Copy one sound's settings to every sound of its kind",
        count,
        kind
      )
    }

    // MARK: Opening

    static let export = string("video-editor.project.export", defaultValue: "Export", comment: "Primary action of a video project: render to a new file")
    static let importTitle = string("video-editor.project.import-title", defaultValue: "Import a Video Project", comment: "Open panel title")
    static let importMessage = string(
      "video-editor.project.import-message",
      defaultValue: "Choose a .matter project folder made by a recorder.",
      comment: "Open panel message for importing a video project"
    )
    static let importProject = string("video-editor.project.import", defaultValue: "Import…", comment: "Import a video project")
    static let openProject = string("video-editor.project.open", defaultValue: "Open Project", comment: "Open an existing video project")
    static let importAgain = string("video-editor.project.import-again", defaultValue: "Import as New Project", comment: "Import a recording again as a second project")

    static func alreadyImportedTitle(_ title: String) -> String {
      format(
        "video-editor.project.already-imported-title",
        defaultValue: "“%@” is already in Matter",
        comment: "Alert when a project bundle was imported before",
        title
      )
    }

    static func alreadyImportedMessage(_ date: String) -> String {
      format(
        "video-editor.project.already-imported-message",
        defaultValue: "Last edited %@. Open it to carry on with your edits, or import this recording again as a separate project.",
        comment: "Alert body when a project bundle was imported before",
        date
      )
    }

    static func cannotOpenTitle(_ name: String) -> String {
      format(
        "video-editor.project.cannot-open-title",
        defaultValue: "Couldn't open “%@”",
        comment: "Alert title when a project bundle cannot be imported",
        name
      )
    }

    static let notAProject = string(
      "video-editor.project.not-a-project",
      defaultValue: "This folder isn't a Matter video project (it has no valid project.json).",
      comment: "Import error"
    )

    static func unsupportedVersion(_ version: Int) -> String {
      format(
        "video-editor.project.unsupported-version",
        defaultValue: "This project was made for a newer Matter (format version %d).",
        comment: "Import error",
        version
      )
    }

    static func unsafePath(_ path: String) -> String {
      format(
        "video-editor.project.unsafe-path",
        defaultValue: "project.json points outside the project: %@",
        comment: "Import error",
        path
      )
    }

    static func missingFile(_ path: String) -> String {
      format(
        "video-editor.project.missing-file",
        defaultValue: "A file the project needs is missing: %@",
        comment: "Import error",
        path
      )
    }

    // MARK: Projects list

    static let projectsTitle = string("video-editor.project.projects", defaultValue: "Projects", comment: "Header of the video projects list")
    static let noProjects = string(
      "video-editor.project.no-projects",
      defaultValue: "Recorded projects (.matter folders) show up here once opened. Drop one on this window or use Import.",
      comment: "Empty projects list"
    )
    static let showInFinder = string("video-editor.project.show-in-finder", defaultValue: "Show in Finder", comment: "Reveal a project's folder")
    static let deleteProject = string("video-editor.project.delete", defaultValue: "Delete Project…", comment: "Delete a video project")
    static let moveToTrash = string("video-editor.project.move-to-trash", defaultValue: "Move to Trash", comment: "Confirm deleting a project")
    static let deleteProjectMessage = string(
      "video-editor.project.delete-message",
      defaultValue: "Matter's copy of the video, its sounds and your edits go to the Trash. The original .matter folder is not touched.",
      comment: "Delete project confirmation body"
    )

    static func deleteProjectTitle(_ title: String) -> String {
      format(
        "video-editor.project.delete-title",
        defaultValue: "Delete “%@”?",
        comment: "Delete project confirmation title",
        title
      )
    }

    static func soundCount(_ count: Int) -> String {
      count == 1
        ? string("video-editor.project.one-sound", defaultValue: "1 sound", comment: "Sound count")
        : format("video-editor.project.sounds-count", defaultValue: "%d sounds", comment: "Sound count", count)
    }
  }
}

extension L10n.VideoProject {
  // MARK: Adding audio

  nonisolated static let addMusic = L10n.string("video-editor.project.add-music", defaultValue: "Add Music…", comment: "Add a music file to the project")
  nonisolated static let addSoundAtPlayhead = L10n.string(
    "video-editor.project.add-sound",
    defaultValue: "Add Sound at Playhead…",
    comment: "Add a sound file at the playhead"
  )
  nonisolated static let addAudioFailed = L10n.string("video-editor.project.add-audio-failed", defaultValue: "Couldn't add the audio", comment: "Alert title")
  nonisolated static let addAudioNeedsProject = L10n.string(
    "video-editor.project.add-audio-needs-project",
    defaultValue: "Sounds and music can be added to video projects.",
    comment: "Error when adding audio outside a project"
  )

  nonisolated static func unreadableAudio(_ name: String) -> String {
    L10n.format(
      "video-editor.project.unreadable-audio",
      defaultValue: "“%@” isn't an audio file Matter can read.",
      comment: "Error when an added audio file cannot be read",
      name
    )
  }

  // MARK: Ducking

  nonisolated static let ducking = L10n.string("video-editor.project.ducking", defaultValue: "Duck under sounds", comment: "Music ducking switch")
  nonisolated static let duckingHint = L10n.string(
    "video-editor.project.ducking-hint",
    defaultValue: "Lower the music while the sounds play",
    comment: "Tooltip for the ducking switch"
  )
  nonisolated static let duckDepth = L10n.string("video-editor.project.duck-depth", defaultValue: "Amount", comment: "How far the music ducks")
  nonisolated static let attack = L10n.string("video-editor.project.attack", defaultValue: "Attack", comment: "Ducking attack time")
  nonisolated static let hold = L10n.string("video-editor.project.hold", defaultValue: "Hold", comment: "Ducking hold time")
  nonisolated static let release = L10n.string("video-editor.project.release", defaultValue: "Release", comment: "Ducking release time")
  nonisolated static let duckUnderVideoAudio = L10n.string(
    "video-editor.project.duck-video-audio",
    defaultValue: "Also under the video's own audio",
    comment: "Ducking also follows the recording's audio"
  )
  nonisolated static let duckUnderVideoAudioHint = L10n.string(
    "video-editor.project.duck-video-audio-hint",
    defaultValue: "Dip where the recording itself is loud (voice, system sound)",
    comment: "Tooltip"
  )

  // MARK: Guides

  nonisolated static let guidesHint = L10n.string(
    "video-editor.project.guides-hint",
    defaultValue: "Title/Action Safe guides (preview only, never exported)",
    comment: "Tooltip for the guides button"
  )
  nonisolated static let guideLayersHint = L10n.string("video-editor.project.guide-layers-hint", defaultValue: "Choose guides", comment: "Tooltip")
  nonisolated static let guideSafeAreas = L10n.string("video-editor.project.guide-safe", defaultValue: "Safe Areas (Action 90%, Title 80%)", comment: "Guide layer")
  nonisolated static let guideCentre = L10n.string("video-editor.project.guide-centre", defaultValue: "Centre", comment: "Guide layer")
  nonisolated static let guideThirds = L10n.string("video-editor.project.guide-thirds", defaultValue: "Thirds", comment: "Guide layer")

  nonisolated static func guideSocialCrop(_ ratio: String) -> String {
    L10n.format("video-editor.project.guide-social", defaultValue: "Social Crop %@", comment: "Guide layer", ratio)
  }
}

extension L10n.VideoProject {
  // MARK: Sounds bar, library, replace

  nonisolated static let soundsCaption = L10n.string("video-editor.project.sounds-caption", defaultValue: "Sounds", comment: "Sounds bar caption")
  nonisolated static let soundsLevel = L10n.string("video-editor.project.sounds-level", defaultValue: "Level", comment: "Master level of all sound effects")
  nonisolated static let soundsLevelHint = L10n.string(
    "video-editor.project.sounds-level-hint",
    defaultValue: "Every sound effect together (the music has its own volume)",
    comment: "Tooltip"
  )
  nonisolated static let library = L10n.string("video-editor.project.library", defaultValue: "Library…", comment: "Open the sound library")
  nonisolated static let libraryHint = L10n.string(
    "video-editor.project.library-hint",
    defaultValue: "Add a sound at the playhead from Video Producer's library, Sound Studio or this project",
    comment: "Tooltip"
  )
  nonisolated static let addFromLibrary = L10n.string("video-editor.project.add-from-library", defaultValue: "Add from Library…", comment: "Menu item")
  nonisolated static let editEllipsis = L10n.string("video-editor.project.edit", defaultValue: "Edit…", comment: "Open the sound inspector")
  nonisolated static let replaceEllipsis = L10n.string("video-editor.project.replace", defaultValue: "Replace…", comment: "Replace a sound")
  nonisolated static let replaceHint = L10n.string(
    "video-editor.project.replace-hint",
    defaultValue: "Pick another sound for every clip using this one",
    comment: "Tooltip"
  )
  nonisolated static let replaceSound = L10n.string("video-editor.project.replace-sound", defaultValue: "Replace This Sound…", comment: "Menu item")
  nonisolated static let soundBarHint = L10n.string(
    "video-editor.project.sound-bar-hint",
    defaultValue: "Click a sound for its volume · ⇧-click selects more · double-click for presets",
    comment: "Sounds bar hint without a selection"
  )
  nonisolated static let libraryTitle = L10n.string("video-editor.project.library-title", defaultValue: "Sound Library", comment: "Sheet title")
  nonisolated static let replaceTitle = L10n.string("video-editor.project.replace-title", defaultValue: "Replace Sound", comment: "Sheet title")
  nonisolated static let currentSound = L10n.string("video-editor.project.current-sound", defaultValue: "Now", comment: "The sound being replaced")
  nonisolated static let newSound = L10n.string("video-editor.project.new-sound", defaultValue: "Replace with", comment: "The candidate sound")
  nonisolated static let searchSounds = L10n.string("video-editor.project.search-sounds", defaultValue: "Search sounds", comment: "Search field")
  nonisolated static let noSoundsFound = L10n.string("video-editor.project.no-sounds", defaultValue: "No sounds match.", comment: "Empty list")
  nonisolated static let onlyThisClip = L10n.string("video-editor.project.only-this-clip", defaultValue: "Only this clip", comment: "Replace only one clip")
  nonisolated static let addAsMusic = L10n.string("video-editor.project.add-as-music", defaultValue: "Add as Music", comment: "Add the sound as the music bed")
  nonisolated static let addAtPlayhead = L10n.string("video-editor.project.add-at-playhead", defaultValue: "Add at Playhead", comment: "Add the sound at the playhead")

  nonisolated static func unavailableSounds(_ count: Int) -> String {
    L10n.format(
      "video-editor.project.unavailable-sounds",
      defaultValue: "%d catalogue sounds are on a drive that isn't connected.",
      comment: "Library footer",
      count
    )
  }

  nonisolated static func replaceClips(_ count: Int) -> String {
    count == 1
      ? L10n.string("video-editor.project.replace-one", defaultValue: "Replace 1 Clip", comment: "Button")
      : L10n.format("video-editor.project.replace-many", defaultValue: "Replace %d Clips", comment: "Button", count)
  }

  nonisolated static func selectAllWithSound(_ count: Int) -> String {
    L10n.format(
      "video-editor.project.select-all-with-sound",
      defaultValue: "Select All with This Sound (%d)",
      comment: "Menu item",
      count
    )
  }

  nonisolated static func selectedCount(_ count: Int) -> String {
    L10n.format("video-editor.project.selected-count", defaultValue: "%d sounds", comment: "Selection count", count)
  }
}

extension L10n.VideoProject {
  // MARK: Lanes, headers, layout

  nonisolated static let soundCaption = L10n.string("video-editor.project.sound-caption", defaultValue: "Sound", comment: "Ghost label: a click adds a sound here")
  nonisolated static let musicCaption = L10n.string("video-editor.project.music-caption", defaultValue: "Music", comment: "Music lane name")
  nonisolated static let soundsLanePlaceholder = L10n.string(
    "video-editor.project.sounds-placeholder",
    defaultValue: "Sounds — click anywhere in this row to add one there",
    comment: "Empty Sounds lane"
  )
  nonisolated static let musicLanePlaceholder = L10n.string(
    "video-editor.project.music-placeholder",
    defaultValue: "Music — click to add a track",
    comment: "Empty Music lane"
  )
  nonisolated static let soundsLaneHeaderHint = L10n.string(
    "video-editor.project.sounds-header-hint",
    defaultValue: "Sounds level: drag up or down, click for the slider and mute",
    comment: "Tooltip on the Sounds lane header"
  )
  nonisolated static let musicLaneHeaderHint = L10n.string(
    "video-editor.project.music-header-hint",
    defaultValue: "Music level: drag up or down, click for the slider and mute",
    comment: "Tooltip on the Music lane header"
  )
  nonisolated static let muteLane = L10n.string("video-editor.project.mute-lane", defaultValue: "Mute this lane", comment: "Lane mute")
  nonisolated static let musicLevelHint = L10n.string(
    "video-editor.project.music-level-hint",
    defaultValue: "Every music clip together, on top of each clip's own volume",
    comment: "Tooltip"
  )
  nonisolated static let timelineDividerHint = L10n.string(
    "video-editor.project.timeline-divider-hint",
    defaultValue: "Drag to give the picture or the timeline more room",
    comment: "Tooltip on the divider above the timeline"
  )
  nonisolated static let selectAllSounds = L10n.string("video-editor.project.select-all-sounds", defaultValue: "Select All Sounds", comment: "Menu item (⌘A)")
}

extension L10n.VideoProject {
  nonisolated static let inThisProject = L10n.string("video-editor.project.in-this-project", defaultValue: "In this project", comment: "Library filter / detail")

  nonisolated static func usedByClips(_ count: Int) -> String {
    L10n.format("video-editor.project.used-by-clips", defaultValue: "×%d in project", comment: "How many clips use a sound", count)
  }
}

extension L10n.VideoProject {
  // MARK: Timeline editing (move, duplicate, copy)

  nonisolated static let duplicateSounds = L10n.string("video-editor.project.duplicate-sounds", defaultValue: "Duplicate", comment: "Menu item (⌘D): the selected sounds again, right after them")
  nonisolated static let copySounds = L10n.string("video-editor.project.copy-sounds", defaultValue: "Copy", comment: "Menu item (⌘C): copy the selected sounds")
  nonisolated static let pasteSoundsHere = L10n.string("video-editor.project.paste-sounds-here", defaultValue: "Paste Here", comment: "Menu item: paste the copied sounds where the pointer is")
}

extension L10n.VideoProject {
  // MARK: Tracks

  nonisolated static let trackClicks = L10n.string("video-editor.project.track-clicks", defaultValue: "Clicks", comment: "Effect track name: clicks, taps")
  nonisolated static let trackKeys = L10n.string("video-editor.project.track-keys", defaultValue: "Keys", comment: "Effect track name: key presses")
  nonisolated static let trackMovement = L10n.string("video-editor.project.track-movement", defaultValue: "Movement", comment: "Effect track name: whooshes, swipes, scrolls")
  nonisolated static let trackAlerts = L10n.string("video-editor.project.track-alerts", defaultValue: "Alerts", comment: "Effect track name: chimes, pops, notifications")
  nonisolated static let trackErrors = L10n.string("video-editor.project.track-errors", defaultValue: "Errors", comment: "Effect track name: error sounds")
  nonisolated static let trackSounds = L10n.string("video-editor.project.track-sounds", defaultValue: "Sounds", comment: "Effect track name: any other sound")
  nonisolated static let newTrack = L10n.string("video-editor.project.new-track", defaultValue: "New Track", comment: "Add an empty effect track")
  nonisolated static let renameTrack = L10n.string("video-editor.project.rename-track", defaultValue: "Rename Track", comment: "Menu item")
  nonisolated static let deleteTrack = L10n.string("video-editor.project.delete-track", defaultValue: "Delete Track", comment: "Menu item: remove an empty added track")
  nonisolated static let deleteTrackHint = L10n.string("video-editor.project.delete-track-hint", defaultValue: "Only an empty track you added can be deleted", comment: "Tooltip")
  nonisolated static let trackName = L10n.string("video-editor.project.track-name", defaultValue: "Name", comment: "Track name field")
  nonisolated static let soloTrack = L10n.string("video-editor.project.solo-track", defaultValue: "Solo: hear only this track (and other soloed ones)", comment: "Tooltip on S")
  nonisolated static let muteTrack = L10n.string("video-editor.project.mute-track", defaultValue: "Mute this track", comment: "Tooltip on M")
  nonisolated static let trackHeaderHint = L10n.string(
    "video-editor.project.track-header-hint",
    defaultValue: "Click the name to select the track's sounds, double-click to rename. Drag up or down for the level.",
    comment: "Tooltip on an effect track header"
  )
  nonisolated static let moveToTrackMenu = L10n.string("video-editor.project.move-to-track-menu", defaultValue: "Move to Track", comment: "Submenu: move the selected sounds onto another track")
  nonisolated static let selectTrack = L10n.string("video-editor.project.select-track", defaultValue: "Select All on This Track", comment: "Menu item")

  nonisolated static func trackNumbered(_ number: Int) -> String {
    L10n.format("video-editor.project.track-numbered", defaultValue: "Track %d", comment: "Name of a new track", number)
  }

}

extension L10n.VideoProject {
  // MARK: Recording and the Audio Producer

  nonisolated static let armTrack = L10n.string("video-editor.project.arm-track", defaultValue: "Record onto this track (R starts)", comment: "Tooltip on R in a track header")
  nonisolated static let recordHere = L10n.string("video-editor.project.record-here", defaultValue: "Record Here", comment: "Menu item: record onto this track from the pointer")
  nonisolated static let trackShort = L10n.string("video-editor.project.track-short", defaultValue: "Track", comment: "Short label of the + Track button")
  nonisolated static let trackVoice = L10n.string("video-editor.project.track-voice", defaultValue: "Voice", comment: "Track name: voice-over takes")
  nonisolated static let record = L10n.string("video-editor.project.record", defaultValue: "Rec", comment: "Button: open the recording panel")
  nonisolated static let recordTitle = L10n.string("video-editor.project.record-title", defaultValue: "Record", comment: "Recording panel title")
  nonisolated static let recordOnto = L10n.string("video-editor.project.record-onto", defaultValue: "Onto", comment: "Recording panel: the track the take goes on")
  nonisolated static let recordStart = L10n.string("video-editor.project.record-start", defaultValue: "Record from the Playhead", comment: "Button")
  nonisolated static let recordStop = L10n.string("video-editor.project.record-stop", defaultValue: "Stop and Keep", comment: "Button while recording")
  nonisolated static let recordCountdown = L10n.string("video-editor.project.record-countdown", defaultValue: "3-2-1 first (the room is measured in the silence)", comment: "Toggle")
  nonisolated static let recordPlaysSound = L10n.string("video-editor.project.record-plays-sound", defaultValue: "Play the video's sound while recording (use headphones)", comment: "Toggle")
  nonisolated static let recordHint = L10n.string(
    "video-editor.project.record-hint",
    defaultValue: "R starts and stops, Space stops, Esc throws the take away. The take replaces nothing: it lands as a clip you can move.",
    comment: "Recording panel hint"
  )
  nonisolated static let recordStatusRecording = L10n.string("video-editor.project.record-recording", defaultValue: "Recording", comment: "Status")
  nonisolated static let recordStatusProcessing = L10n.string("video-editor.project.record-processing", defaultValue: "Cleaning the take…", comment: "Status")
  nonisolated static let recordNoMic = L10n.string("video-editor.project.record-no-mic", defaultValue: "Matter needs Microphone access: System Settings → Privacy & Security.", comment: "Error")
  nonisolated static let recordNoInput = L10n.string("video-editor.project.record-no-input", defaultValue: "No microphone input.", comment: "Error")
  nonisolated static let recordTooShort = L10n.string("video-editor.project.record-too-short", defaultValue: "Too short: nothing was kept.", comment: "Status")
  nonisolated static let recordCancelled = L10n.string("video-editor.project.record-cancelled", defaultValue: "Take thrown away.", comment: "Status")
  nonisolated static let recordNeedsProject = L10n.string("video-editor.project.record-needs-project", defaultValue: "Recording works in a video project.", comment: "Error")

  nonisolated static let audioProducer = L10n.string("video-editor.project.audio-producer", defaultValue: "Audio Producer", comment: "Section and menu item: clean a recorded take")
  nonisolated static let openAudioProducer = L10n.string("video-editor.project.open-audio-producer", defaultValue: "Audio Producer…", comment: "Menu item on a recorded take")
  nonisolated static let producerInput = L10n.string("video-editor.project.producer-input", defaultValue: "Input", comment: "Meter: the take's loudness as recorded")
  nonisolated static let producerRoom = L10n.string("video-editor.project.producer-room", defaultValue: "Room", comment: "Meter: the room's noise level")
  nonisolated static let producerOutput = L10n.string("video-editor.project.producer-output", defaultValue: "Output", comment: "Meter: the cleaned take's level")
  nonisolated static let producerApply = L10n.string("video-editor.project.producer-apply", defaultValue: "Apply", comment: "Button: clean the take again")
  nonisolated static let producerOriginal = L10n.string("video-editor.project.producer-original", defaultValue: "Original", comment: "Button: every step off")
  nonisolated static let producerHint = L10n.string(
    "video-editor.project.producer-hint",
    defaultValue: "Apply cleans the raw recording again; the raw file stays in the project.",
    comment: "Audio Producer hint"
  )
  nonisolated static let producerNoTake = L10n.string("video-editor.project.producer-no-take", defaultValue: "Select a recorded take to clean it here.", comment: "Audio Producer empty state")

  nonisolated static func takeName(_ kind: String, _ number: Int) -> String {
    L10n.format("video-editor.project.take-name", defaultValue: "%@ %d", comment: "Name of a recorded take: Voice 1, Foley 2", kind, number)
  }

  nonisolated static func countdown(_ n: Int) -> String {
    L10n.format("video-editor.project.countdown", defaultValue: "%d · silence", comment: "Recording countdown", n)
  }

  nonisolated static func presetTitle(_ preset: VideoEditorTakeProcessor.Preset) -> String {
    switch preset {
    case .podcast: L10n.string("video-editor.project.preset-podcast", defaultValue: "Podcast", comment: "Voice preset")
    case .natural: L10n.string("video-editor.project.preset-natural", defaultValue: "Natural", comment: "Voice preset")
    case .radio: L10n.string("video-editor.project.preset-radio", defaultValue: "Radio", comment: "Voice preset")
    case .clean: L10n.string("video-editor.project.preset-clean", defaultValue: "Clean", comment: "Foley preset")
    case .tight: L10n.string("video-editor.project.preset-tight", defaultValue: "Tight", comment: "Foley preset")
    case .raw: L10n.string("video-editor.project.preset-raw", defaultValue: "Raw", comment: "Foley preset")
    }
  }

  nonisolated static func stepTitle(_ step: VideoEditorTakeProcessor.Step) -> String {
    switch step {
    case .highPass: L10n.string("video-editor.project.step-high-pass", defaultValue: "High-pass", comment: "Audio Producer step")
    case .noise: L10n.string("video-editor.project.step-noise", defaultValue: "Noise reduction", comment: "Audio Producer step")
    case .gate: L10n.string("video-editor.project.step-gate", defaultValue: "Gate", comment: "Audio Producer step")
    case .deEss: L10n.string("video-editor.project.step-de-ess", defaultValue: "De-esser", comment: "Audio Producer step")
    case .eq: L10n.string("video-editor.project.step-eq", defaultValue: "Voice EQ", comment: "Audio Producer step")
    case .compressor: L10n.string("video-editor.project.step-compressor", defaultValue: "Compressor", comment: "Audio Producer step")
    case .loudness: L10n.string("video-editor.project.step-loudness", defaultValue: "Loudness", comment: "Audio Producer step")
    }
  }
}

// MARK: - Studio layout (panels, side column, selection bar)

extension L10n.VideoProject {
  nonisolated static let tracksCaption = L10n.string("video-editor.project.tracks-caption", defaultValue: "Tracks", comment: "Caption over the timeline's track headers")
  nonisolated static let selectionCaption = L10n.string("video-editor.project.selection-caption", defaultValue: "Selection", comment: "Side panel caption when sounds are selected")
  nonisolated static let noSelectionCaption = L10n.string("video-editor.project.no-selection-caption", defaultValue: "No selection", comment: "Side panel caption when nothing is selected")
  nonisolated static let keysCaption = L10n.string("video-editor.project.keys-caption", defaultValue: "Keys", comment: "Side panel caption over the keyboard shortcuts")
  nonisolated static let soundCaptionShort = L10n.string("video-editor.project.sound-caption-short", defaultValue: "Sound", comment: "Side panel caption over one sound's settings")
  nonisolated static let close = L10n.string("video-editor.project.close", defaultValue: "Close", comment: "Close a side panel")
  nonisolated static let factFrom = L10n.string("video-editor.project.fact-from", defaultValue: "From", comment: "Start time of the selection")
  nonisolated static let factTo = L10n.string("video-editor.project.fact-to", defaultValue: "To", comment: "End time of the selection")
  nonisolated static let factLength = L10n.string("video-editor.project.fact-length", defaultValue: "Length", comment: "Duration")
  nonisolated static let factTrack = L10n.string("video-editor.project.fact-track", defaultValue: "Track", comment: "The track(s) of the selection")
  nonisolated static let factTracks = L10n.string("video-editor.project.fact-tracks", defaultValue: "Tracks", comment: "How many tracks the project has")
  nonisolated static let factSounds = L10n.string("video-editor.project.fact-sounds", defaultValue: "Sounds", comment: "How many sounds the project has")
  nonisolated static let factArmed = L10n.string("video-editor.project.fact-armed", defaultValue: "Rec onto", comment: "The track a recording goes to")
  nonisolated static let listen = L10n.string("video-editor.project.listen", defaultValue: "Listen", comment: "Play the selected sound alone")
  nonisolated static let duplicateShort = L10n.string("video-editor.project.duplicate-short", defaultValue: "Duplicate", comment: "Duplicate the selected sounds")
  nonisolated static let replaceShort = L10n.string("video-editor.project.replace-short", defaultValue: "Replace", comment: "Replace the selected sound")
  nonisolated static let editShort = L10n.string("video-editor.project.edit-short", defaultValue: "Edit", comment: "Open the selected sound's settings")
  nonisolated static let deleteShort = L10n.string("video-editor.project.delete-short", defaultValue: "Delete", comment: "Delete the selected sounds")
  nonisolated static let audioProducerShort = L10n.string("video-editor.project.audio-producer-short", defaultValue: "Audio Producer", comment: "Open the Audio Producer for a take")
  nonisolated static let playShort = L10n.string("video-editor.project.play-short", defaultValue: "Play", comment: "Transport button label")
  nonisolated static let pauseShort = L10n.string("video-editor.project.pause-short", defaultValue: "Pause", comment: "Transport button label while playing")
  nonisolated static let stopShort = L10n.string("video-editor.project.stop-short", defaultValue: "Stop", comment: "Stop recording")
  nonisolated static let keyPlay = L10n.string("video-editor.project.key-play", defaultValue: "Play / pause", comment: "Shortcut list")
  nonisolated static let keyRecord = L10n.string("video-editor.project.key-record", defaultValue: "Record on the armed track", comment: "Shortcut list")
  nonisolated static let keyAdd = L10n.string("video-editor.project.key-add", defaultValue: "Click: add to the selection", comment: "Shortcut list")
  nonisolated static let keyRange = L10n.string("video-editor.project.key-range", defaultValue: "Click: range on a track", comment: "Shortcut list")
  nonisolated static let keyCopyDrag = L10n.string("video-editor.project.key-copy-drag", defaultValue: "Drag: drop copies", comment: "Shortcut list")
  nonisolated static let keyDuplicate = L10n.string("video-editor.project.key-duplicate", defaultValue: "Duplicate", comment: "Shortcut list")
  nonisolated static let keyNudge = L10n.string("video-editor.project.key-nudge", defaultValue: "Nudge a frame (⇧ ten)", comment: "Shortcut list")
  nonisolated static let keyDelete = L10n.string("video-editor.project.key-delete", defaultValue: "Delete", comment: "Shortcut list")
  nonisolated static let keyDeselect = L10n.string("video-editor.project.key-deselect", defaultValue: "Select none", comment: "Shortcut list")
  nonisolated static func selectedShort(_ count: Int) -> String {
    String(format: L10n.string("video-editor.project.selected-short", defaultValue: "%d selected", comment: "How many sounds are selected"), count)
  }
  nonisolated static func clipCount(_ count: Int) -> String {
    String(format: L10n.string("video-editor.project.clip-count", defaultValue: "%d clips", comment: "How many clips a track has"), count)
  }
}
