// Runs EasyAudio (EasyAudio/, unchanged) on a file, without its window. Stems starts it once for each stem it cleans.
//
//   easyaudio describe                                     its presets and controls, as JSON
//   easyaudio clean --in a.wav --out b.wav --preset NAME [--set id=value]... [--removed]
//
// clean prints how far it is as JSON lines. The result has the same length and timing as the original. --removed writes
// what cleaning takes out instead.
#include <juce_audio_utils/juce_audio_utils.h>
#include "PluginProcessor.h"
#include <iostream>

using juce::String;
using juce::var;

static var object (std::initializer_list<std::pair<const char*, var>> fields)
{
    auto* o = new juce::DynamicObject();
    for (auto& [name, value] : fields) o->setProperty (name, value);
    return var (o);
}

static void say (const var& line) { std::cout << juce::JSON::toString (line, true) << std::endl; }
static int fail (const String& message) { say (object ({ { "error", message } })); return 1; }

// Controls that only matter while playing live or listening in the plugin's own window, or that old projects need.
static bool isShown (const String& id)
{
    static const juce::StringArray hidden { "bypass", "delta", "abMatch", "liveMode", "osLive", "monoHzLive", "monoSlopeLive", "ioLink",
                                            "bassAudition", "tsOn", "tsAttack", "tsSustain", "s1Asym", "s2Asym", "s3Asym" };
    return ! hidden.contains (id);
}

static String group (const String& id)
{
    auto starts = [&] (const char* text) { return id.startsWith (text); };
    if (starts ("declick")) return "De-Click";
    if (juce::StringArray { "enhanceOn", "sub", "subNote", "lowHarm", "midHarm", "highHarm", "air", "airBandGain", "airBandFreq" }.contains (id)) return "Restore";
    if (starts ("motion") || starts ("xover") || (starts ("b") && juce::CharacterFunctions::isDigit (id[1]))) return "Motion";
    if (starts ("s1")) return "Shaper, Low";
    if (starts ("s2")) return "Shaper, Mid";
    if (starts ("s3")) return "Shaper, High";
    if (starts ("satOn") || starts ("shXover") || starts ("clip") || starts ("osRender")) return "Shaper";
    if (starts ("eqMid")) return "Mid EQ";
    if (starts ("eqSide")) return "Side EQ";
    if (starts ("mono") || juce::StringArray { "stereoOn", "widthAbove", "balance", "midVolume", "sideVolume" }.contains (id)) return "Stereo";
    if (juce::StringArray { "input", "output", "autoGain" }.contains (id)) return "Level";
    return "Clean";
}

static String unit (juce::RangedAudioParameter& p)
{
    const auto text = p.getText (p.getDefaultValue(), 32), id = p.getParameterID();
    if (id == "clipLookahead") return "ms";
    if (id == "balance" || id.endsWith ("Lean") || id.endsWith ("MS") || id.endsWith ("TS")) return "%";
    for (auto* known : { "%", "dB", "ms", "Hz" }) if (text.endsWith (known)) return known;
    return text.startsWith ("1:") ? "ratio" : "";
}

static float value (juce::RangedAudioParameter& p) { return p.convertFrom0to1 (p.getValue()); }

// Stems' faders set the levels, so nothing here follows the loudness: that would bring back quiet leakage it just took out.
static void neutral (ClarityAudioProcessor& p) { p.apvts.getParameter (ParamID::autoGain)->setValueNotifyingHost (0.0f); }

static std::vector<juce::RangedAudioParameter*> controls (ClarityAudioProcessor& p)
{
    std::vector<juce::RangedAudioParameter*> all;
    for (auto* any : p.getParameters())
        if (auto* control = dynamic_cast<juce::RangedAudioParameter*> (any); control != nullptr && isShown (control->getParameterID())) all.push_back (control);
    return all;
}

static int describe()
{
    ClarityAudioProcessor processor;
    neutral (processor);
    juce::Array<var> list, presets;
    std::map<String, float> standard;
    for (auto* p : controls (processor))
    {
        const auto id = p->getParameterID();
        const auto& range = p->getNormalisableRange();
        juce::Array<var> choices;
        if (auto* c = dynamic_cast<juce::AudioParameterChoice*> (p)) for (auto& name : c->choices) choices.add (name);
        standard[id] = value (*p);
        list.add (object ({ { "id", id }, { "name", p->getName (64) }, { "group", group (id) }, { "unit", unit (*p) }, { "least", range.start }, { "most", range.end },
                            { "step", range.interval }, { "skew", range.skew }, { "standard", value (*p) }, { "choices", choices },
                            { "isSwitch", dynamic_cast<juce::AudioParameterBool*> (p) != nullptr } }));
    }
    for (int i = 0; i < processor.getNumPrograms(); ++i)
    {
        processor.setCurrentProgram (i);
        auto* changes = new juce::DynamicObject();
        for (auto* p : controls (processor))
            if (std::abs (value (*p) - standard[p->getParameterID()]) > 1e-4f) changes->setProperty (p->getParameterID(), value (*p));
        presets.add (object ({ { "name", processor.getProgramName (i) }, { "values", var (changes) } }));
    }
    say (object ({ { "controls", list }, { "presets", presets } }));
    return 0;
}

static int clean (const juce::StringArray& words)
{
    juce::File in, out;
    String preset;
    juce::StringArray settings;
    bool removed = false;
    for (int i = 1; i < words.size(); ++i)
    {
        const auto word = words[i];
        if (word == "--removed") { removed = true; continue; }
        if (i + 1 >= words.size()) return fail (word + " needs a value.");
        const auto next = words[++i];
        if (word == "--in") in = juce::File (next);
        else if (word == "--out") out = juce::File (next);
        else if (word == "--preset") preset = next;
        else if (word == "--set") settings.add (next);
        else return fail ("There is no option " + word + ".");
    }

    juce::AudioFormatManager formats;
    formats.registerBasicFormats();
    std::unique_ptr<juce::AudioFormatReader> reader (formats.createReaderFor (in));
    if (reader == nullptr) return fail (in.getFileName() + " can't be read.");
    const int channels = (int) reader->numChannels, block = 512;
    if (channels < 1 || channels > 2) return fail (in.getFileName() + " has more than two channels.");
    const auto length = (int) reader->lengthInSamples;

    ClarityAudioProcessor processor;
    if (channels == 1)
    {
        juce::AudioProcessor::BusesLayout mono;
        mono.inputBuses.add (juce::AudioChannelSet::mono());
        mono.outputBuses.add (juce::AudioChannelSet::mono());
        if (! processor.setBusesLayout (mono)) return fail ("This can't be cleaned in mono.");
    }
    neutral (processor);
    int program = -1;
    for (int i = 0; i < processor.getNumPrograms(); ++i) if (processor.getProgramName (i) == preset) program = i;
    if (program < 0) return fail ("There is no preset called " + preset + ".");
    processor.setCurrentProgram (program);
    for (auto& setting : settings)
    {
        const auto id = setting.upToFirstOccurrenceOf ("=", false, false);
        auto* p = isShown (id) ? processor.apvts.getParameter (id) : nullptr;
        if (p == nullptr) return fail ("There is no control called " + id + ".");
        p->setValueNotifyingHost (p->convertTo0to1 (setting.fromFirstOccurrenceOf ("=", false, false).getFloatValue()));
    }
    processor.setNonRealtime (true);
    processor.setRateAndBufferSizeDetails (reader->sampleRate, block);
    processor.prepareToPlay (reader->sampleRate, block);
    const int latency = processor.getLatencySamples();

    juce::AudioBuffer<float> input (channels, length), result (channels, length), buffer (channels, block);
    if (! reader->read (&input, 0, length, 0, true, channels > 1)) return fail (in.getFileName() + " can't be read to its end.");
    juce::MidiBuffer midi;
    int told = 0;
    for (int at = 0; at < length + latency; at += block)
    {
        buffer.clear();
        const int fresh = juce::jlimit (0, block, length - at);
        for (int c = 0; c < channels && fresh > 0; ++c) buffer.copyFrom (c, 0, input, c, at, fresh);
        processor.processBlock (buffer, midi);
        const int skip = juce::jlimit (0, block, latency - at), to = at + skip - latency, count = std::min (block - skip, length - to);
        for (int c = 0; c < channels && count > 0; ++c) result.copyFrom (c, to, buffer, c, skip, count);
        const int percent = (int) (100.0 * at / (length + latency));
        if (percent >= told + 2) { told = percent; say (object ({ { "progress", percent / 100.0 } })); }
    }
    if (removed) for (int c = 0; c < channels; ++c) { result.applyGain (c, 0, length, -1.0f); result.addFrom (c, 0, input, c, 0, length); }

    // A 24-bit file can't go past full level, so a stem that would is turned down as a whole.
    const float peak = result.getMagnitude (0, length);
    if (! std::isfinite (peak)) return fail ("These settings don't give a usable result.");
    if (peak > 0.999f) result.applyGain (0.999f / peak);

    out.deleteFile();
    std::unique_ptr<juce::FileOutputStream> stream (out.createOutputStream());
    if (stream == nullptr) return fail (out.getFullPathName() + " can't be written.");
    juce::WavAudioFormat wav;
    std::unique_ptr<juce::AudioFormatWriter> writer (wav.createWriterFor (stream.get(), reader->sampleRate, (unsigned) channels, 24, {}, 0));
    if (writer == nullptr) return fail (out.getFileName() + " can't be written.");
    stream.release();
    if (! writer->writeFromAudioSampleBuffer (result, 0, length) || ! writer->flush()) return fail (out.getFileName() + " can't be written. The disk may be full.");
    say (object ({ { "progress", 1.0 }, { "peak", juce::Decibels::gainToDecibels (std::min (peak, 0.999f), -120.0f) }, { "lowered", peak > 0.999f } }));
    return 0;
}

int main (int argc, char** argv)
{
    juce::ScopedJuceInitialiser_GUI juce;
    juce::StringArray words;
    for (int i = 1; i < argc; ++i) words.add (String::fromUTF8 (argv[i]));
    if (words[0] == "describe") return describe();
    if (words[0] == "clean") return clean (words);
    return fail ("easyaudio takes describe or clean.");
}
