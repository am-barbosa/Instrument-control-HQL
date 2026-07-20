function result = autotunePidGain(moku_pid, varargin)
%AUTOTUNEPIDGAIN  Autotune the Moku:Go PID proportional gain for a fringe
%   (phase-quadrature) lock by minimising the residual error.
%
%   result = autotunePidGain(moku_pid, 'int_crossover', fci, ...
%       'int_saturation', sat, ...) sweeps the channel-1 proportional gain
%   upward while watching the error signal (the PID "Control1" monitor, the
%   phase-quadrature error held at 0 V) and tracks the residual error RMS.
%   As the gain rises the RMS first FALLS (the loop suppresses drift and
%   noise better) and then RISES again once the loop starts to peak/ring
%   near its unity-gain frequency. The tightest stable lock is at the
%   minimum of that curve, so the routine finds the minimum and sets the
%   proportional gain a small margin below it.
%
%   This RMS-versus-gain method replaces an earlier spectral-peak detector
%   that mistook static features (mains hum, acoustic lines, the servo
%   bump) for the onset of oscillation and returned nonsensically low
%   gains. A static line is present at every gain, so it cannot create a
%   spurious *minimum*; only genuine loop peaking turns the RMS back up.
%
%   The integrator crossover and saturation are held fixed and only the
%   flat proportional gain is tuned: a change in optical power rescales the
%   fringe slope (V/m), a frequency-flat factor, so re-running this after a
%   power change restores the same operating point with the crossover (Hz)
%   and saturation (dB) left correct.
%
%   Name-value options:
%     'channel'          PID channel (default 1)
%     'int_crossover'    integrator crossover (Hz), REQUIRED (held fixed)
%     'int_saturation'   integrator saturation (dB), REQUIRED (held fixed)
%     'monitor_channel'  Moku monitor probe carrying the error (default 1)
%     'monitor_source'   monitor source (default 'Control1' = ch-1 error)
%     'trigger_source'   scope trigger source (default 'ProbeA')
%     'start_gain_dB'    starting proportional gain (default -40)
%     'step_dB'          gain increment per step (default 2)
%     'max_gain_dB'      ceiling for the sweep (default 20, clamped to +-60)
%     'turn_up_factor'   stop once RMS rises to this * its running minimum
%                        (default 1.3)
%     'backoff_dB'       dB set below the RMS-minimum gain (default 2)
%     'ring_growth_dB'   a spectral band growing by this much versus the
%                        low-gain baseline flags hard ringing (default 12)
%     'max_error_v'      abort if |error| exceeds this (default 0.5 V)
%     'settle_pause'     pause after a gain change before measuring (0.3 s)
%     'n_frames'         frames averaged per gain point (default 3)
%     'f_ugf_hint'       expected unity-gain freq, sets timebase (default 5e4)
%     'progress_fcn'     handle @(str) called with status text (optional)
%     'abort_fcn'        handle returning true to abort early (optional)
%
%   Returns a struct with fields:
%     success        logical -- true if an optimal gain was set
%     prop_gain_dB   chosen proportional gain (dB), left applied on success
%     rms_opt        residual error RMS (V) at the chosen gain
%     Ku_dB          approx. ultimate gain (dB), where RMS turned up / rang
%     Tu             approx. ultimate period (s)  [NaN if not found]
%     f_ugf          estimated unity-gain frequency (Hz)
%     f_ci_suggest   suggested integrator crossover (Hz) = f_ugf/8, capped
%                    at the Moku:Go maximum of 31.25 kHz
%     message        human-readable summary
%
%   The proportional gain is restored to 'start_gain_dB' on any abort or
%   error.

MOKU_GO_FCI_MAX = 31.25e3;   % Moku:Go integrator crossover ceiling (Hz)

p = inputParser();
p.addRequired('moku_pid');
p.addParameter('channel', 1);
p.addParameter('int_crossover', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('int_saturation', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('monitor_channel', 1);
p.addParameter('monitor_source', 'Control1');
p.addParameter('trigger_source', 'ProbeA');
p.addParameter('start_gain_dB', -40);
p.addParameter('step_dB', 2);
p.addParameter('max_gain_dB', 20);
p.addParameter('turn_up_factor', 1.3);
p.addParameter('backoff_dB', 2);
p.addParameter('ring_growth_dB', 12);
p.addParameter('max_error_v', 0.5);
p.addParameter('settle_pause', 0.3);
p.addParameter('n_frames', 3);
p.addParameter('f_ugf_hint', 5e4);
p.addParameter('progress_fcn', []);
p.addParameter('abort_fcn', []);
p.parse(moku_pid, varargin{:});
opt = p.Results;

assert(~isempty(opt.int_crossover) && ~isempty(opt.int_saturation), ...
    ['autotunePidGain: ''int_crossover'' and ''int_saturation'' must be ', ...
     'supplied so they can be held fixed while only the proportional ', ...
     'gain is swept.']);

ch      = opt.channel;
mon_ch  = opt.monitor_channel;
ch_fld  = sprintf('ch%d', mon_ch);
max_g   = min(60, max(-60, opt.max_gain_dB));

result = struct('success', false, 'prop_gain_dB', opt.start_gain_dB, ...
    'rms_opt', NaN, 'Ku_dB', NaN, 'Tu', NaN, 'f_ugf', NaN, ...
    'f_ci_suggest', NaN, 'message', '');

    function report(str)
        if ~isempty(opt.progress_fcn); opt.progress_fcn(str); end
    end
    function tf = aborted()
        tf = ~isempty(opt.abort_fcn) && opt.abort_fcn();
    end
    function ok = applyGain(g)
        % Returns false (instead of throwing) when the Moku rejects/coerces
        % the (prop_gain, int_crossover, int_saturation) combination -- the
        % Moku:Go cannot realize an arbitrary proportional gain at a given
        % integrator crossover, and it errors rather than silently coercing.
        try
            moku_pid.set_by_frequency(ch, ...
                'prop_gain',      g, ...
                'int_crossover',  opt.int_crossover, ...
                'int_saturation', opt.int_saturation, ...
                'strict', true);
            ok = true;
        catch
            ok = false;
        end
    end

try
    % Route the error signal to a monitor probe and set up the scope.
    % A ~20-cycle window at the expected unity-gain frequency keeps enough
    % low-frequency resolution while holding the Nyquist rate above f_ugf.
    span = min(2e-2, max(5e-4, 20 / max(1e2, opt.f_ugf_hint)));
    moku_pid.set_monitor(mon_ch, opt.monitor_source);
    moku_pid.set_timebase(0, span);
    moku_pid.set_trigger('type', 'Edge', 'source', opt.trigger_source, ...
        'level', 0);

    % Low-gain baseline: error RMS and spectrum with the loop soft.
    if ~applyGain(opt.start_gain_dB)
        result.message = sprintf(['The Moku rejected the starting gain %+.1f dB ', ...
            'at int. crossover %.0f Hz / saturation %.1f dB (unrealizable ', ...
            'combination). Lower the integrator crossover or the start gain.'], ...
            opt.start_gain_dB, opt.int_crossover, opt.int_saturation);
        return
    end
    pause(opt.settle_pause);
    [base_rms, ~, base_E, base_f] = measureError();
    report(sprintf('Baseline error RMS = %.3g V at %+.1f dB', ...
        base_rms, opt.start_gain_dB));

    best_rms  = Inf;    best_g = opt.start_gain_dB;
    top_g     = NaN;    f_ugf  = NaN;    ringing = false;
    moku_limited = false;
    g         = opt.start_gain_dB;

    while g <= max_g
        if aborted()
            applyGain(opt.start_gain_dB);
            result.message = 'Aborted by user.';
            return
        end

        if ~applyGain(g)
            % Realizable ceiling: the Moku will not accept this gain at the
            % current integrator crossover. Stop and fall back to best_g.
            moku_limited = true;
            top_g = g;
            applyGain(best_g);
            report(sprintf(['Moku rejected P = %+.1f dB (unrealizable at ', ...
                'int. crossover %.0f Hz); stopping at the realizable limit.'], ...
                g, opt.int_crossover));
            break
        end
        pause(opt.settle_pause);
        [rms_v, peak_v, E, f] = measureError();

        % How much has any band grown relative to the soft-loop baseline?
        % Genuine loop ringing grows steeply with gain; static lines do not.
        [growth_dB, f_grow] = maxSpectralGrowth(E, base_E, f, span);

        report(sprintf('P = %+.1f dB : RMS %.3g V (min %.3g V), +%.1f dB @ %.0f Hz', ...
            g, rms_v, min(best_rms, rms_v), growth_dB, f_grow));

        % Safety: never let the lock swing beyond the linear range.
        if peak_v > opt.max_error_v
            applyGain(opt.start_gain_dB);
            result.message = sprintf(['Error excursion %.3g V exceeded the ', ...
                '%.3g V limit at %+.1f dB; reverted. Lower start_gain_dB or ', ...
                'raise max_error_v if this is expected.'], ...
                peak_v, opt.max_error_v, g);
            return
        end

        if rms_v < best_rms
            best_rms = rms_v;
            best_g   = g;
        end

        % Hard ringing: a band has grown far above baseline.
        if growth_dB >= opt.ring_growth_dB
            top_g   = g;
            f_ugf   = f_grow;
            ringing = true;
            report(sprintf('Ringing onset at %+.1f dB (~%.0f Hz).', g, f_grow));
            break
        end

        % Soft turn-up: RMS has climbed back above its minimum -> past the
        % optimum, stop before it rings.
        if g > opt.start_gain_dB && rms_v > opt.turn_up_factor * best_rms
            top_g = g;
            f_ugf = f_grow;
            report(sprintf('RMS turned up at %+.1f dB; optimum ~%+.1f dB.', ...
                g, best_g));
            break
        end

        g = g + opt.step_dB;
    end

    final_g = max(-60, best_g - opt.backoff_dB);
    if ~applyGain(final_g)
        final_g = best_g;        % best_g was realizable; the backoff was not
        applyGain(best_g);
    end

    if isfinite(f_ugf) && f_ugf > 0
        Tu           = 1 / f_ugf;
        f_ci_suggest = min(MOKU_GO_FCI_MAX, f_ugf / 8);
    else
        Tu           = NaN;
        f_ci_suggest = NaN;
    end

    result.success      = true;
    result.prop_gain_dB = final_g;
    result.rms_opt      = best_rms;
    result.Ku_dB        = top_g;      % NaN if the sweep hit the ceiling first
    result.Tu           = Tu;
    result.f_ugf        = f_ugf;
    result.f_ci_suggest = f_ci_suggest;

    if moku_limited
        result.message = sprintf(['The Moku could not realize gains at/above ', ...
            '%+.1f dB with int. crossover %.0f Hz (RMS still %.3g V at the ', ...
            'limit); set P = %+.1f dB. Lower the integrator crossover to allow ', ...
            'a higher proportional gain.'], top_g, opt.int_crossover, best_rms, final_g);
    elseif ~isfinite(top_g)
        result.message = sprintf(['RMS still improving at the %+.1f dB ', ...
            'ceiling (min %.3g V); set P = %+.1f dB. Raise max_gain_dB to ', ...
            'explore higher, or confirm the loop can take more gain.'], ...
            max_g, best_rms, final_g);
    else
        extra = '';
        if isfinite(f_ci_suggest)
            extra = sprintf([' Ringing ~%.0f Hz => suggested int. crossover ', ...
                '~%.0f Hz (f_ugf/8); integrator left unchanged.'], ...
                f_ugf, f_ci_suggest);
        end
        if ringing
            how = 'ringing';
        else
            how = 'RMS turn-up';
        end
        result.message = sprintf(['Optimum at %+.1f dB (RMS %.3g V, %s near ', ...
            '%+.1f dB); set P = %+.1f dB (%.0f dB below).%s'], ...
            best_g, best_rms, how, top_g, final_g, opt.backoff_dB, extra);
    end
    report(result.message);

catch ME
    try, applyGain(opt.start_gain_dB); catch, end
    result.success = false;
    result.message = sprintf('Error during autotune: %s', ME.message);
end

    % ---- nested: one error measurement (RMS, peak, magnitude spectrum) --
    function [rms_v, peak_v, E, f] = measureError()
        rms_acc  = zeros(1, opt.n_frames);
        peak_acc = zeros(1, opt.n_frames);
        E = []; f = [];
        for k = 1:opt.n_frames
            data = moku_pid.get_data();
            e = data.(ch_fld);
            e = e(:).';
            e = e(isfinite(e));
            if isempty(e)
                rms_acc(k) = 0; peak_acc(k) = 0;
                continue
            end
            rms_acc(k)  = std(e);
            peak_acc(k) = max(abs(e));
            if k == opt.n_frames    % keep the last frame's spectrum
                dt = mean(diff(data.time));
                [E, f] = errorSpectrum(e, dt);
            end
        end
        rms_v  = median(rms_acc);
        peak_v = max(peak_acc);
    end
end

% ---- local: one-sided magnitude spectrum of the error -------------------
function [E, f] = errorSpectrum(e, dt)
    n = numel(e);
    if n < 16 || ~isfinite(dt) || dt <= 0
        E = []; f = []; return
    end
    e = e - mean(e);
    w = 0.5 - 0.5*cos(2*pi*(0:n-1)/(n-1));   % Hann window (no toolbox needed)
    E = abs(fft(e .* w));
    E = E(1:floor(n/2));
    f = (0:numel(E)-1) / (n*dt);
end

% ---- local: largest band growth (dB) of E over E_base, ignoring drift ---
%      Returns the growth and the frequency at which it is largest. -------
function [growth_dB, f_peak] = maxSpectralGrowth(E, E_base, f, span)
    growth_dB = 0; f_peak = NaN;
    if isempty(E) || isempty(E_base) || isempty(f)
        return
    end
    m = min([numel(E), numel(E_base), numel(f)]);
    if m < 4
        return
    end
    E = E(1:m); E_base = E_base(1:m); f = f(1:m);

    % Ignore the lowest frequencies (slow drift, not loop ringing).
    f_lo = max(5/span, 200);
    band = f >= f_lo;
    if nnz(band) < 4
        return
    end
    ratio_dB = 20*log10((E(band) + eps) ./ (E_base(band) + eps));
    fb = f(band);
    [growth_dB, ipk] = max(ratio_dB);
    f_peak = fb(ipk);
end
